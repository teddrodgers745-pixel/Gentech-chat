// Copyright (c) 2026 Minkail. All rights reserved.

// L36-one-card (Tedd, 2026-12-25): в чате ОДНА карточка вместо
// двух (компактный блок документа + карточка файла). Заголовок,
// начало текста, «Показать текст»/«Скрыть текст», внизу строка
// файла: иконка, имя, формат, размер, страницы. Кнопок
// «Открыть документ»/«Сохранить»/«Поделиться» на карточке нет:
// тап по телу карточки открывает встроенный просмотрщик, где
// сверху формат чипами и действия. Явная кнопка «Открыть в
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
import '../theme.dart';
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
              requested, candidate.type, candidate.language)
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
      if (_missing && mounted) setState(() => _missing = false);
      return;
    }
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
    if (!mounted) return;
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
                      Icon(Icons.description_rounded,
                          size: 20, color: p.accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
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
                      ),
                    ],
                  ),
                  if (widget.excerpt.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      widget.excerpt,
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
                  Wrap(
                    spacing: 4,
                    children: [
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
                    ],
                  ),
                  Divider(height: 14, color: p.divider),
                  if (meta != null)
                    _fileRow(p, meta)
                  else if (widget.unavailableFormat != null)
                    Text(
                      'Формат ${generatedFileFormatLabel(widget.unavailableFormat!)} '
                      'пока не собирается. Тап — открыть документ в '
                      'доступном формате.',
                      key: const ValueKey('document_file_unavailable'),
                      style: TextStyle(
                          fontSize: 12.5, color: p.muted, height: 1.35),
                    )
                  else
                    Text(
                      'Файл ещё не собран. Тап — просмотр и выбор формата.',
                      style: TextStyle(fontSize: 12.5, color: p.muted),
                    ),
                  if (meta != null && (_missing || _stale)) ...[
                    const SizedBox(height: 8),
                    Text(
                      _missing
                          ? 'Файл не найден на устройстве. Документ на '
                              'месте, файл можно пересобрать.'
                          : 'Документ в Canvas изменён после сборки '
                              'файла. Карточка хранит прежнюю версию.',
                      style: TextStyle(
                          fontSize: 12.5, color: p.muted, height: 1.35),
                    ),
                    if (widget.onRebuild != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          key: const ValueKey('generated_file_rebuild'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: _busy ? null : _rebuild,
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                          label: const Text('Пересобрать'),
                        ),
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

  Widget _fileRow(Palette p, GeneratedFileMeta meta) {
    final metaLine = <String>[
      generatedFileFormatLabel(meta.format),
      generatedFileSizeLabel(meta.sizeBytes),
      if (meta.pageCount != null) generatedFilePagesLabel(meta.pageCount!),
    ].join(' · ');
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: Icon(generatedFileFormatIcon(meta.format),
              size: 18, color: p.accent),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                meta.fileName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: p.text,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                metaLine,
                style: TextStyle(fontSize: 12.5, color: p.muted),
              ),
            ],
          ),
        ),
        Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
      ],
    );
  }
}
