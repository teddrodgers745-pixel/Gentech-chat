// Copyright (c) 2026 Minkail. All rights reserved.

// L36-one-card + L37-no-twins (Tedd, 2026-12-25): в чате ОДНА
// карточка и одна личность документа, без «близнецов»
// (заголовок документа сверху + тот же файл именем-дефисами
// снизу). Шапка: иконка текущего формата + человеческий
// заголовок, под ним мета одной строкой «PDF · 24 КБ ·
// 2 страницы», начало текста максимум 4 строки (Tedd: в
// переделке без близнецов урезали до 2, вернуть как было
// чуть больше, чтобы описание читалось),
// «Открыть в Canvas», под ним «Показать текст»/«Скрыть текст»
// (порядок по Tedd). Имя файла в чате не
// показывается: оно живёт в просмотрщике при сохранении/
// шаринге и в снеке пути. Кнопок
// «Открыть документ»/«Сохранить»/«Поделиться» на карточке нет:
// тап по телу карточки открывает встроенный просмотрщик, где
// сверху строка «Формат» и действия. Явная кнопка «Открыть в
// Canvas» на карточке ведёт в редактор на правку (выбор Tedd).
// Тапы по «Показать текст», «Открыть в Canvas» и «Пересобрать»
// просмотрщик не открывают.
// Устаревание и пересборка остаются на карточке: это состояние
// файла, а не экспорт. Несобираемый формат (DOCX и т.п.) — та же
// карточка с честной пометкой, тап открывает просмотрщик в
// доступном формате.

import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../features/canvas/canvas_document.dart';
import '../features/canvas/canvas_store.dart';
import '../features/canvas/file_intent.dart';
import '../features/canvas/file_viewer_screen.dart';
import '../features/canvas/generated_file_service.dart';
import '../models/chat_message.dart';
import '../models/generated_file.dart';
import 'generated_file_card.dart' show generatedFileFormatIcon;

/// Открывает просмотрщик файла этого сообщения. Источник —
/// текущий документ Canvas с правками, если он уже открывался,
/// иначе кандидат из текста ответа. После правок в Canvas
/// просмотрщик перечитывает источник тем же путём и честно
/// помечает файл устаревшим.
Future<void> openGeneratedFileViewer(
  BuildContext context, {
  required ChatMessage message,
  required String chatId,
  required CanvasCandidate candidate,
  Future<void> Function()? onOpenCanvas,
  void Function(GeneratedFileMeta meta)? onMetaChanged,
  PdfPageRenderer? pdfRenderer,
}) async {
  Future<GeneratedFileSource?> resolve() async {
    CanvasDocument? doc;
    try {
      doc = await CanvasStore()
          .load(CanvasDocument.idFor(chatId, message.id));
    } catch (_) {
      doc = null;
    }
    return resolveGeneratedFileSource(document: doc, candidate: candidate);
  }

  final source = await resolve();
  if (source == null || !context.mounted) return;
  final meta = message.generatedFile;
  final requested = message.requestedFileFormat;
  final unavailable = meta == null &&
          requested.isNotEmpty &&
          !isSupportedGeneratedFormat(
              requested, candidate.type, candidate.language,
              contentType: candidate.contentType)
      ? requested
      : null;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => FileViewerScreen(
        source: source,
        messageId: message.id,
        meta: meta,
        initialFormat: meta?.format,
        unavailableFormat: unavailable,
        onOpenCanvas: onOpenCanvas,
        onResolveSource: resolve,
        // L56: метаданные карточки живые: Canvas после правки
        // обновляет message.generatedFile, просмотрщик по
        // возвращении подхватит пересобранный файл.
        onResolveMeta: () async => message.generatedFile,
        onMetaChanged: onMetaChanged,
        pdfRenderer: pdfRenderer,
      ),
    ),
  );
}

class DocumentFileCard extends StatefulWidget {
  final ChatMessage message;
  final String chatId;
  final CanvasCandidate candidate;

  /// Начало документа без разметки (compactDocumentExcerpt).
  final String excerpt;
  final double size;

  /// Полный текст в чате по «Показать текст».
  final List<Widget> Function() expandedBuilder;

  /// Тап по телу карточки — просмотрщик файла.
  final VoidCallback? onTapViewer;

  /// Кнопка «Открыть в Canvas» на карточке — редактор на правку.
  final VoidCallback? onOpenCanvas;

  /// Пересобрать файл из текущего документа при устаревании или
  /// пропавшем файле.
  final Future<void> Function()? onRebuild;

  /// Запрошенный формат, который пока не собирается ('docx'...),
  /// когда готового файла нет: честная пометка на той же карточке.
  final String? unavailableFormat;

  const DocumentFileCard({
    super.key,
    required this.message,
    required this.chatId,
    required this.candidate,
    required this.excerpt,
    required this.size,
    required this.expandedBuilder,
    this.onTapViewer,
    this.onOpenCanvas,
    this.onRebuild,
    this.unavailableFormat,
  });

  @override
  State<DocumentFileCard> createState() => _DocumentFileCardState();
}

class _DocumentFileCardState extends State<DocumentFileCard> {
  bool _expanded = false;
  bool _stale = false;
  bool _missing = false;
  bool _busy = false;

  /// L63: ключ последней запущенной проверки и её номер.
  /// Раньше _check() (File.exists + загрузка документа Canvas с
  /// диска) запускался на КАЖДУЮ перестройку карточки — а при
  /// стриминге список перестраивается каждые 60 мс: десятки
  /// параллельных проверок, устаревший результат мог прийти
  /// позже свежего и переключить stale/missing туда-обратно,
  /// карточка меняла высоту и дёргала список (живой тест #1084).
  String? _checkKey;
  DateTime? _checkAt;
  int _checkToken = 0;

  GeneratedFileMeta? get _meta => widget.message.generatedFile;

  @override
  void initState() {
    super.initState();
    _checkSync();
    _check();
  }

  @override
  void didUpdateWidget(DocumentFileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Возврат из Canvas/просмотрщика перестраивает список: метаданные
    // могли смениться (конвертация), документ — отредактироваться.
    _checkSync();
    _check();
  }

  void _checkSync() {
    final meta = _meta;
    _stale = meta != null &&
        isGeneratedFileStale(meta, widget.candidate.text);
  }

  Future<void> _check() async {
    final meta = _meta;
    if (meta == null) {
      _checkKey = null;
      if (_missing && mounted) setState(() => _missing = false);
      return;
    }
    final key = '${meta.sourceHash}|${meta.localPath}|'
        '${widget.candidate.text.hashCode}';
    // Тот же ключ в пределах паузы не перепроверяем (стриминг
    // перестраивает каждые 60 мс); позже — можно: возврат из
    // Canvas с правкой документа должен обновить stale.
    final now = DateTime.now();
    if (key == _checkKey &&
        _checkAt != null &&
        now.difference(_checkAt!) < const Duration(milliseconds: 1500)) {
      return;
    }
    _checkKey = key;
    _checkAt = now;
    final token = ++_checkToken;
    final exists =
        meta.localPath.isNotEmpty && await File(meta.localPath).exists();
    String? currentText;
    try {
      final doc = await CanvasStore().load(
          CanvasDocument.idFor(widget.chatId, widget.message.id));
      currentText = doc?.text;
    } catch (_) {
      currentText = null;
    }
    currentText ??= widget.candidate.text;
    // Устаревший результат не применяем: проверка новее уже идёт.
    if (!mounted || token != _checkToken) return;
    final stale = isGeneratedFileStale(meta, currentText);
    if (stale != _stale || _missing == exists) {
      setState(() {
        _stale = stale;
        _missing = !exists;
      });
    }
  }

  Future<void> _rebuild() async {
    final rebuild = widget.onRebuild;
    if (_busy || rebuild == null) return;
    setState(() => _busy = true);
    try {
      await rebuild();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final candidate = widget.candidate;
    final meta = _meta;
    final title = candidate.title.trim().isEmpty
        ? 'Документ'
        : candidate.title.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          color: p.card,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            key: const ValueKey('document_file_card'),
            borderRadius: BorderRadius.circular(16),
            onTap: widget.onTapViewer,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          meta != null
                              ? generatedFileFormatIcon(meta.format)
                              : Icons.description_rounded,
                          size: 18,
                          color: p.accent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: widget.size,
                                fontWeight: FontWeight.w600,
                                color: p.text,
                                height: 1.3,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _metaLine(meta),
                              key: ValueKey(widget.unavailableFormat != null && meta == null
                                  ? 'document_file_unavailable'
                                  : 'document_file_meta'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  TextStyle(fontSize: 12.5, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded,
                          size: 20, color: p.muted),
                    ],
                  ),
                  if (widget.excerpt.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      widget.excerpt,
                      key: const ValueKey('document_file_excerpt'),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: (widget.size * 0.85).clamp(12.5, 16.0),
                        color: p.muted,
                        height: 1.45,
                      ),
                    ),
                  ],
                  const SizedBox(height: 2),
                  // Порядок по Tedd: «Открыть в Canvas» выше,
                  // «Показать текст» под ним. Колонка, а не Wrap,
                  // чтобы порядок держался на любой ширине.
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.onOpenCanvas != null)
                        TextButton.icon(
                          key: const ValueKey('document_file_open_canvas'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: widget.onOpenCanvas,
                          icon: const Icon(Icons.dashboard_rounded,
                              size: 17),
                          label: const Text('Открыть в Canvas'),
                        ),
                      TextButton.icon(
                        key: const ValueKey('compact_document_toggle'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding:
                              const EdgeInsets.symmetric(horizontal: 6),
                        ),
                        onPressed: () =>
                            setState(() => _expanded = !_expanded),
                        icon: Icon(
                          _expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 17,
                        ),
                        label: Text(
                            _expanded ? 'Скрыть текст' : 'Показать текст'),
                      ),
                    ],
                  ),
                  if (meta != null && (_missing || _stale)) ...[
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            _missing
                                ? 'Файл не найден на устройстве, '
                                    'документ на месте.'
                                : 'Документ изменён после сборки '
                                    'файла.',
                            style: TextStyle(
                                fontSize: 12.5,
                                color: p.muted,
                                height: 1.35),
                          ),
                        ),
                        if (widget.onRebuild != null)
                          TextButton.icon(
                            key: const ValueKey('generated_file_rebuild'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6),
                            ),
                            onPressed: _busy ? null : _rebuild,
                            icon: const Icon(Icons.refresh_rounded,
                                size: 17),
                            label: const Text('Пересобрать'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: 12),
          ...widget.expandedBuilder(),
        ],
      ],
    );
  }

  /// Мета одной строкой под заголовком. Несобираемый формат —
  /// честная пометка здесь же, без второй личности файла.
  String _metaLine(GeneratedFileMeta? meta) {
    if (meta != null) {
      return <String>[
        generatedFileFormatLabel(meta.format),
        generatedFileSizeLabel(meta.sizeBytes),
        if (meta.pageCount != null)
          generatedFileCountLabel(meta.format, meta.pageCount!),
      ].join(' · ');
    }
    final unavailable = widget.unavailableFormat;
    if (unavailable != null) {
      return 'Формат ${generatedFileFormatLabel(unavailable)} '
          'пока не собирается';
    }
    return 'Файл ещё не собран';
  }
}
