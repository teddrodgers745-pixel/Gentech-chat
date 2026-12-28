// Copyright (c) 2026 Minkail. All rights reserved.

// L34-file-card + L36-one-card + L37-no-twins (Tedd,
// 2026-12-25): карточка готового файла в чате для коротких
// документов (длинные документные сообщения показывает одна
// объединённая карточка DocumentFileCard). Одна личность:
// иконка формата + человеческий заголовок, мета одной строкой;
// имени файла с дефисами в чате нет. Кнопок экспорта на
// карточке нет: тап открывает встроенный просмотрщик, где сверху формат чипами и
// «Поделиться»/«Сохранить»/«Открыть в Canvas».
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
import '../models/chat_message.dart';
import '../models/generated_file.dart';

IconData generatedFileFormatIcon(String format) {
  switch (format) {
    case 'pdf':
      return Icons.picture_as_pdf_rounded;
    case 'html':
      return Icons.code_rounded;
    case 'md':
      return Icons.description_rounded;
    case 'txt':
      return Icons.article_rounded;
    case 'csv':
      return Icons.table_chart_rounded;
    case 'pptx':
      return Icons.slideshow_rounded;
    default:
      return Icons.insert_drive_file_rounded;
  }
}

class GeneratedFileCard extends StatefulWidget {
  final ChatMessage message;
  final String chatId;

  /// Тап по телу карточки — встроенный просмотрщик файла.
  final VoidCallback? onTap;

  /// Кнопка «Открыть в Canvas» на карточке — редактор на правку.
  final VoidCallback? onOpenCanvas;

  /// Пересобрать файл из текущего документа (кнопка при устаревании
  /// или пропавшем файле). null — кнопки пересборки нет.
  final Future<void> Function()? onRebuild;

  const GeneratedFileCard({
    super.key,
    required this.message,
    required this.chatId,
    this.onTap,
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

  /// L63: как в DocumentFileCard — проверка с диска не на каждую
  /// перестройку и без применения устаревших результатов, иначе
  /// stale/missing переключаются туда-обратно и карточка дёргает
  /// список изменением высоты (живой тест #1084).
  String? _checkKey;
  DateTime? _checkAt;
  int _checkToken = 0;

  GeneratedFileMeta get _meta => widget.message.generatedFile!;

  /// Текст документа из самого ответа: по нему устаревание видно
  /// синхронно при первом показе, без ожидания IO. Документ Canvas
  /// с правками уточняет проверку асинхронно в [_checkStaleOnly].
  String _candidateText() {
    final candidate = canvasCandidateFor(
      widget.message.content,
      force: widget.message.chatToolId == 'create_document',
      contentType: widget.message.documentContentType,
    );
    return candidate?.text ?? widget.message.content;
  }

  /// Человеческий заголовок документа, а не имя файла с
  /// дефисами (L37-no-twins): имя живёт в просмотрщике при
  /// сохранении/шаринге и в снеке пути.
  String get _title {
    final candidate = canvasCandidateFor(
      widget.message.content,
      force: widget.message.chatToolId == 'create_document',
      contentType: widget.message.documentContentType,
    );
    final title = candidate?.title.trim() ?? '';
    if (title.isNotEmpty) return title;
    final name = _meta.fileName;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final human = stem.replaceAll(RegExp(r'[-_]+'), ' ').trim();
    return human.isEmpty ? 'Документ' : human;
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
      // Возврат из Canvas с правкой: метаданные те же, документ
      // мог измениться. _check сам троттлит повторные вызовы,
      // перестройки стриминга/листания диск не дёргают.
      _check();
    }
  }

  Future<void> _check() async {
    final meta = _meta;
    final key = '${meta.sourceHash}|${meta.localPath}|'
        '${widget.message.content.hashCode}';
    final now = DateTime.now();
    if (key == _checkKey &&
        _checkAt != null &&
        now.difference(_checkAt!) < const Duration(milliseconds: 1500)) {
      return;
    }
    _checkKey = key;
    _checkAt = now;
    final token = ++_checkToken;
    final exists = await File(meta.localPath).exists();
    if (!mounted || token != _checkToken) return;
    if (_missing != !exists) {
      setState(() => _missing = !exists);
    }
    await _checkStaleOnly(token);
  }

  Future<void> _checkStaleOnly(int token) async {
    String? currentText;
    try {
      final doc = await CanvasStore()
          .load(CanvasDocument.idFor(widget.chatId, widget.message.id));
      currentText = doc?.text;
    } catch (_) {
      currentText = null;
    }
    currentText ??= _candidateText();
    if (!mounted || token != _checkToken) return;
    final stale = isGeneratedFileStale(_meta, currentText);
    if (stale != _stale) {
      setState(() => _stale = stale);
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
      if (meta.pageCount != null) generatedFileCountLabel(meta.format, meta.pageCount!),
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 2),
      child: Material(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: const ValueKey('generated_file_card'),
          borderRadius: BorderRadius.circular(16),
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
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
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(generatedFileFormatIcon(meta.format),
                    size: 20, color: p.accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _title,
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
              Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
            ],
          ),
          if (_missing || _stale) ...[
            const SizedBox(height: 8),
            Text(
              _missing
                  ? 'Файл не найден на устройстве. Документ на месте, '
                      'файл можно пересобрать.'
                  : 'Документ изменён после сборки файла.',
              style: TextStyle(fontSize: 12.5, color: p.muted, height: 1.35),
            ),
          ],
          Wrap(
            spacing: 4,
            children: [
              if (widget.onOpenCanvas != null)
                TextButton.icon(
                  key: const ValueKey('generated_file_open_canvas'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: widget.onOpenCanvas,
                  icon: const Icon(Icons.dashboard_rounded, size: 17),
                  label: const Text('Открыть в Canvas'),
                ),
              if ((_stale || _missing) && widget.onRebuild != null)
                TextButton.icon(
                  key: const ValueKey('generated_file_rebuild'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: _busy ? null : _rebuild,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('Пересобрать'),
                ),
            ],
          ),
            ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Честная карточка вместо файла формата, который приложение пока не
/// собирает (DOCX/XLSX) или не собирает из этого типа документа
/// (PDF из HTML): документ готов, готовность не изображается, тап
/// открывает просмотрщик в доступном формате (L36).
class UnavailableFormatCard extends StatelessWidget {
  final String requestedFormat;
  final VoidCallback? onTap;

  const UnavailableFormatCard({
    super.key,
    required this.requestedFormat,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final label = generatedFileFormatLabel(requestedFormat);
    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 2),
      child: Material(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          key: const ValueKey('unavailable_format_card'),
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    requestedFormat == 'pdf'
                        ? 'PDF из HTML-документа пока не собирается: '
                            'исходник страницы — не её рендер. Тап — '
                            'открыть документ в доступном формате.'
                        : 'Формат $label пока не собирается. Тап — '
                            'открыть документ в доступном формате.',
                    style: TextStyle(
                        fontSize: 13, color: p.text, height: 1.4),
                  ),
                ),
                Icon(Icons.chevron_right_rounded,
                    size: 20, color: p.muted),
              ],
            ),
          ),
        ),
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
  String contentType = '',
}) {
  final p = settings.palette;
  final formats =
      availableGeneratedFormats(type, language, contentType: contentType);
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
                leading: Icon(generatedFileFormatIcon(format), color: p.accent),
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
