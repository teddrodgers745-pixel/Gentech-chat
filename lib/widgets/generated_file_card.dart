// Copyright (c) 2026 Minkail. All rights reserved.

// L34-file-card: карточка готового файла в чате (Tedd, 2026-12-25).
// Появляется под ответом, когда приложение само собрало файл из
// документа Canvas: по распознанному запросу («сделай PDF про…»),
// по кнопке «Сделать файлом» или из инструмента «Создание
// документа» с названным форматом. Кнопки: сохранить в публичную
// Download/GenTech, поделиться, открыть документ в Canvas.
//
// Если документ в Canvas изменили после сборки, карточка честно
// показывает это и даёт «Пересобрать» одной кнопкой: файл молча не
// подменяется, в Download могла уже уйти прежняя версия.

import 'dart:io';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../features/canvas/canvas_document.dart';
import '../features/canvas/canvas_store.dart';
import '../features/canvas/file_intent.dart';
import '../features/canvas/generated_file_service.dart';
import '../models/chat_message.dart';
import '../models/generated_file.dart';

IconData _formatIcon(String format) {
  switch (format) {
    case 'pdf':
      return Icons.picture_as_pdf_rounded;
    case 'html':
      return Icons.code_rounded;
    case 'md':
      return Icons.description_rounded;
    case 'txt':
      return Icons.article_rounded;
    default:
      return Icons.insert_drive_file_rounded;
  }
}

class GeneratedFileCard extends StatefulWidget {
  final ChatMessage message;
  final String chatId;
  final VoidCallback? onOpenCanvas;

  /// Пересобрать файл из текущего документа (кнопка при устаревании
  /// или пропавшем файле). null — кнопки пересборки нет.
  final Future<void> Function()? onRebuild;

  const GeneratedFileCard({
    super.key,
    required this.message,
    required this.chatId,
    this.onOpenCanvas,
    this.onRebuild,
  });

  @override
  State<GeneratedFileCard> createState() => _GeneratedFileCardState();
}

class _GeneratedFileCardState extends State<GeneratedFileCard> {
  bool _stale = false;
  bool _missing = false;
  bool _busy = false;

  GeneratedFileMeta get _meta => widget.message.generatedFile!;

  /// Текст документа из самого ответа: по нему устаревание видно
  /// синхронно при первом показе, без ожидания IO. Документ Canvas
  /// с правками уточняет проверку асинхронно в [_checkStaleOnly].
  String _candidateText() {
    final candidate = canvasCandidateFor(
      widget.message.content,
      force: widget.message.chatToolId == 'create_document',
    );
    return candidate?.text ?? widget.message.content;
  }

  @override
  void initState() {
    super.initState();
    _stale = isGeneratedFileStale(_meta, _candidateText());
    _check();
  }

  @override
  void didUpdateWidget(GeneratedFileCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Возврат из Canvas перестраивает список сообщений: перепроверить
    // устаревание по текущему документу, а не по состоянию при
    // первом показе карточки.
    if (oldWidget.message.generatedFile?.sourceHash != _meta.sourceHash ||
        oldWidget.message.content != widget.message.content) {
      _stale = isGeneratedFileStale(_meta, _candidateText());
      _check();
    } else {
      _checkStaleOnly();
    }
  }

  Future<void> _check() async {
    final exists = await File(_meta.localPath).exists();
    if (!mounted) return;
    if (_missing != !exists) {
      setState(() => _missing = !exists);
    }
    await _checkStaleOnly();
  }

  Future<void> _checkStaleOnly() async {
    String? currentText;
    try {
      final doc = await CanvasStore()
          .load(CanvasDocument.idFor(widget.chatId, widget.message.id));
      currentText = doc?.text;
    } catch (_) {
      currentText = null;
    }
    currentText ??= _candidateText();
    if (!mounted) return;
    final stale = isGeneratedFileStale(_meta, currentText);
    if (stale != _stale) {
      setState(() => _stale = stale);
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final saved = await saveGeneratedFileToDownloads(_meta);
      _snack(saved.inPublicDownloads
          ? 'Сохранено: ${saved.path}'
          : 'Сохранено в папку приложения: ${saved.path}');
    } catch (_) {
      _snack('Не удалось сохранить файл. Попробуйте «Пересобрать».');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await shareGeneratedFile(_meta);
    } catch (_) {
      _snack('Не удалось поделиться файлом. Попробуйте «Пересобрать».');
    } finally {
      if (mounted) setState(() => _busy = false);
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
    final meta = _meta;
    final metaLine = <String>[
      generatedFileFormatLabel(meta.format),
      generatedFileSizeLabel(meta.sizeBytes),
      if (meta.pageCount != null) generatedFilePagesLabel(meta.pageCount!),
    ].join(' · ');
    return Container(
      key: const ValueKey('generated_file_card'),
      margin: const EdgeInsets.only(top: 10, bottom: 2),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      decoration: BoxDecoration(
        color: p.card,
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
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(_formatIcon(meta.format),
                    size: 20, color: p.accent),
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
                        fontSize: 14.5,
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
            ],
          ),
          if (_missing || _stale) ...[
            const SizedBox(height: 8),
            Text(
              _missing
                  ? 'Файл не найден на устройстве. Документ на месте, '
                      'файл можно пересобрать.'
                  : 'Документ в Canvas изменён после сборки файла. '
                      'Карточка хранит прежнюю версию.',
              style: TextStyle(fontSize: 12.5, color: p.muted, height: 1.35),
            ),
          ],
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 0,
            children: [
              if ((_stale || _missing) && widget.onRebuild != null)
                TextButton.icon(
                  key: const ValueKey('generated_file_rebuild'),
                  onPressed: _busy ? null : _rebuild,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('Пересобрать'),
                ),
              TextButton.icon(
                key: const ValueKey('generated_file_save'),
                onPressed: _busy || _missing ? null : _save,
                icon: const Icon(Icons.download_rounded, size: 17),
                label: const Text('Сохранить в Download'),
              ),
              TextButton.icon(
                key: const ValueKey('generated_file_share'),
                onPressed: _busy || _missing ? null : _share,
                icon: const Icon(Icons.share_rounded, size: 17),
                label: const Text('Поделиться'),
              ),
              if (widget.onOpenCanvas != null)
                TextButton.icon(
                  key: const ValueKey('generated_file_open_canvas'),
                  onPressed: widget.onOpenCanvas,
                  icon: const Icon(Icons.dashboard_rounded, size: 17),
                  label: const Text('Открыть в Canvas'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Честная карточка вместо файла формата, который приложение пока не
/// собирает (DOCX/XLSX/PPTX) или не собирает из этого типа документа
/// (PDF из HTML): документ готов, файл предлагается в доступных
/// форматах, готовность не изображается.
class UnavailableFormatCard extends StatelessWidget {
  final String requestedFormat;
  final List<String> availableFormats;
  final Future<void> Function(String format)? onMakeFormat;

  const UnavailableFormatCard({
    super.key,
    required this.requestedFormat,
    required this.availableFormats,
    this.onMakeFormat,
  });

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final label = generatedFileFormatLabel(requestedFormat);
    return Container(
      key: const ValueKey('unavailable_format_card'),
      margin: const EdgeInsets.only(top: 10, bottom: 2),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            requestedFormat == 'pdf'
                ? 'PDF из HTML-документа пока не собирается: исходник '
                    'страницы — не её рендер. Документ готов в Canvas, '
                    'файл можно сделать в доступном формате:'
                : 'Формат $label пока не собирается. Документ готов '
                    'в Canvas, файл можно сделать в доступном формате:',
            style: TextStyle(fontSize: 13, color: p.text, height: 1.4),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            children: [
              for (final format in availableFormats)
                TextButton.icon(
                  key: ValueKey('unavailable_format_$format'),
                  onPressed: onMakeFormat == null
                      ? null
                      : () => onMakeFormat!(format),
                  icon: Icon(_formatIcon(format), size: 17),
                  label: Text(generatedFileFormatLabel(format)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Лист выбора формата для кнопки «Сделать файлом» под ответом.
/// Нижний отступ по системной панели, как починенные шторки Canvas
/// в #983: последний пункт не уезжает под навигацию Android.
/// Возвращает код формата или null при отмене.
Future<String?> showGeneratedFileFormatSheet(
  BuildContext context, {
  required CanvasDocType type,
  required String language,
}) {
  final p = settings.palette;
  final formats = availableGeneratedFormats(type, language);
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: p.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      // L35-sheet-inset (живой баг Tedd): отступ берётся из
      // контекста САМОЙ шторки, а не вызывающего. Кнопка живёт
      // внутри SafeArea чата, где viewPadding уже съеден в ноль, —
      // прежний расчёт давал 0 и пункт «Текст (.txt)» уезжал под
      // системную навигационную панель. Контекст модального
      // маршрута SafeArea не проходил, там viewPadding настоящий.
      // viewInsets учитываем тем же максимумом: если клавиатура
      // ещё открыта, лист не должен прятаться и под неё.
      final mq = MediaQuery.of(ctx);
      final bottomInset = mq.viewPadding.bottom > mq.viewInsets.bottom
          ? mq.viewPadding.bottom
          : mq.viewInsets.bottom;
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Сделать файлом',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: p.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Файл соберётся на устройстве из этого документа, '
              'без нового запроса к модели.',
              style: TextStyle(fontSize: 12.5, color: p.muted, height: 1.35),
            ),
            const SizedBox(height: 8),
            for (final format in formats)
              ListTile(
                key: ValueKey('make_file_format_$format'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(_formatIcon(format), color: p.accent),
                title: Text(
                  '${generatedFileFormatLabel(format)} (.$format)',
                  style: TextStyle(fontSize: 14.5, color: p.text),
                ),
                trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                onTap: () => Navigator.of(ctx).pop(format),
              ),
          ],
        ),
      );
    },
  );
}
