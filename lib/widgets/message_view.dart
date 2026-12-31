// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
// ignore: unnecessary_import
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/github.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';
// G1-video-player: плеер вынесен в единый VideoPlayerCard
// (video_player_card.dart) — тот же код работает в чате, в полном
// экране и в галерее. Сам video_player здесь больше не используется;
// импорт сохранён по правилам проекта.
// ignore: unused_import
import 'package:video_player/video_player.dart';

import 'package:http/http.dart' as http;

import '../app_state.dart';
import 'markdown_image_policy.dart';
import '../core/generation/async_job_executor.dart';
// ignore: unused_import
import '../core/utils/currency_format.dart';
import '../core/utils/device_media_saver.dart';
import '../core/utils/reasoning_mapper.dart';
import '../core/models/gen_error_mapper.dart';
import '../core/models/message_part.dart';
import '../features/canvas/canvas_document.dart';
import '../features/canvas/file_intent.dart';
import '../features/chat/widgets/error_bubble.dart';
import '../features/gallery/artifacts_gallery_screen.dart';
import '../models.dart';
import '../services/tts_service.dart';
import '../theme.dart';
import 'audio_result_card.dart';
import 'file_card.dart';
import 'document_file_card.dart';
import 'generated_file_card.dart';
import 'fullscreen_image_viewer.dart';
import 'thinking_indicator.dart';
import 'tool_call_card.dart';
import 'video_player_card.dart';

/// Одно сообщение: пользовательское или ответ модели.
/// L27: открытие внешней ссылки из текста ответа и чипов источников.
/// Раньше у MarkdownBody не было onTapLink: ссылки рисовались
/// подчёркнутыми, но тап никуда не вёл (живой тест Tedd).
@visibleForTesting
Future<void> Function(String url)? debugExternalUrlOpener;

Future<void> openExternalUrl(String? href) async {
  final url = (href ?? '').trim();
  if (url.isEmpty) return;
  final override = debugExternalUrlOpener;
  if (override != null) {
    await override(url);
    return;
  }
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' &&
          uri.scheme != 'https' &&
          uri.scheme != 'mailto' &&
          uri.scheme != 'tel')) {
    return;
  }
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
}

/// L27: числовая цитата вида [3] без URL в тексте связывается с
/// третьим источником из аннотаций провайдера, если он есть.
/// Цитаты, уже являющиеся markdown-ссылками ([3](url)), не трогаем.
@visibleForTesting
String linkifyNumericCitations(String data, List<String> citationUrls) {
  if (citationUrls.isEmpty) return data;
  return data.replaceAllMapped(
    RegExp(r'\[(\d{1,3})\](?![(\[:])'),
    (m) {
      final n = int.parse(m.group(1)!);
      if (n < 1 || n > citationUrls.length) return m.group(0)!;
      final url = citationUrls[n - 1].trim();
      if (!url.startsWith('http')) return m.group(0)!;
      return '[$n](<$url>)';
    },
  );
}

class MessageView extends StatelessWidget {
  final ChatMessage message;
  final bool streaming;
  final VoidCallback? onRegenerate;

  /// L42: продолжить именно этот прерванный ответ в то же
  /// сообщение с контекстом исходного запроса. Отдельно от
  /// onRegenerate: повтор создаёт ответ заново, продолжение
  /// дописывает частичный текст.
  final VoidCallback? onContinueInterrupted;

  /// Части сообщения (ImagePart/VideoPart/AudioPart) для прямого отображения.
  /// По умолчанию пусто: обычные сообщения рендерятся как раньше.
  final List<MessagePart> parts;

  /// I2-image-restore-chat: возобновление зависшей асинхронной задачи
  /// по нажатию «Повторить» на карточке ожидания (без нового POST и
  /// без новой оплаты). null — кнопка не показывается.
  final ValueChanged<String>? onResumePendingJob;

  /// Canvas v1: открыть ответ документом отдельным экраном.
  /// Кнопка показывается только для длинных ответов, кодовых блоков
  /// и HTML (canvasCandidateFor) и только когда обработчик задан.
  final VoidCallback? onOpenCanvas;

  /// L34-file-card: чат этого сообщения — по паре чат+сообщение
  /// карточка готового файла находит документ Canvas и проверяет,
  /// не изменили ли его после сборки файла.
  final String chatId;

  /// Собрать файл выбранного формата из документа этого ответа
  /// локально, без нового запроса к модели (кнопка «Сделать файлом»
  /// и кнопки доступных форматов на честной карточке DOCX/XLSX).
  final Future<void> Function(String format)? onMakeFile;

  /// Пересобрать уже показанный файл из текущего документа Canvas.
  final Future<void> Function()? onRebuildFile;

  /// L36-viewer: открыть Canvas из просмотрщика файла и дождаться
  /// возврата, чтобы просмотрщик перечитал документ и честно
  /// пометил файл устаревшим после правок.
  final Future<void> Function()? onOpenCanvasAsync;

  /// L36-viewer: файл пересобран в просмотрщике (смена формата) —
  /// обновить метаданные на сообщении и сохранить чат.
  final void Function(GeneratedFileMeta meta)? onFileMetaChanged;

  const MessageView({
    super.key,
    required this.message,
    this.streaming = false,
    this.onRegenerate,
    this.onContinueInterrupted,
    this.parts = const <MessagePart>[],
    this.onResumePendingJob,
    this.onOpenCanvas,
    this.chatId = '',
    this.onMakeFile,
    this.onRebuildFile,
    this.onOpenCanvasAsync,
    this.onFileMetaChanged,
  });

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[settings, settings.fontSizeN]),
      builder: (context, _) {
        final p = settings.palette;
        final size = settings.fontSizeN.value;

        Widget buildBody() {
          if (message.isToolCall) {
            return ToolCallCard(message: message);
          }

          // Сообщение-ошибка генерации: рендерится через ErrorBubble.
          // L41: 'interrupted' — не карточка ошибки: частичный
          // текст рендерится как обычный ответ, под ним плашка
          // «Ответ прервался…» с «Продолжить» (см. ниже).
          if (message.role != 'user' &&
              message.errorCode.trim().isNotEmpty &&
              message.errorCode.trim() != 'interrupted' &&
              message.errorCode.trim() != 'streaming') {
            final err = GenErrorMapper.fromCode(
              message.errorCode.trim(),
              details: message.errorText,
            );
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: ErrorBubble(error: err, onRetry: onRegenerate),
            );
          }

          if (message.role == 'user') {
            return Align(
              alignment: Alignment.centerRight,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 680),
                margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  message.content,
                  // L17-typography: реплика пользователя — гротеск и
                  // чуть мельче ответа модели (книжная антиква), чтобы
                  // вопрос и ответ не уравнивались по весу. Inter уже
                  // в списке шрифтов приложения (bodyFonts).
                  style: fontStyle(
                    'Inter',
                    size: (size * 0.94).clamp(12.0, 28.0).toDouble(),
                    color: p.text,
                    height: 1.4,
                  ),
                ),
              ),
            );
          }

          // L59: живой стрим определяет и маркер на самом сообщении,
          // а не только флаг списка: карточка вызова инструмента
          // после ответа делает его не последним, флаг streaming
          // гаснет, а генерация ещё идёт.
          final liveStreaming =
              streaming || message.errorCode.trim() == 'streaming';
          // L59: запрос документа/файла известен до первого токена
          // (инструмент либо формат на сообщении) — итогом такого
          // запроса является карточка, а не простыня текста.
          final documentRequest =
              message.chatToolId == 'create_document' ||
                  message.requestedFileFormat.isNotEmpty;
          final streamingDocument = liveStreaming && documentRequest;

          // Плашка «Думает...»: стриминг идёт, текст ответа ещё пуст, а
          // уровень размышлений не выключен — reasoning-модели думают
          // 10-20 секунд до первого токена, показываем счётчик секунд.
          // У документа своя плашка ниже, дубля нет.
          final thinking = liveStreaming &&
              !streamingDocument &&
              message.content.isEmpty &&
              ReasoningMapper.fromId(settings.reasoningLevel) !=
                  ReasoningLevel.off;

          // L34-file-card: документ этого ответа (короткий документ
          // инструмента — в обход порога, уточняющий вопрос
          // документом не является) и карточки файла под ответом.
          final toolDocument = message.chatToolId == 'create_document';
          final canvasCandidate = message.content.trim().isEmpty ||
                  (toolDocument && isCanvasClarification(message.content))
              ? null
              : canvasCandidateFor(message.content,
                      force: toolDocument,
                      contentType: message.documentContentType);
          final showUnavailableFormat = !liveStreaming &&
              message.generatedFile == null &&
              message.requestedFileFormat.isNotEmpty &&
              canvasCandidate != null &&
              !isSupportedGeneratedFormat(
                message.requestedFileFormat,
                canvasCandidate.type,
                canvasCandidate.language,
                contentType: canvasCandidate.contentType,
              );

          // L35-compact-document (живой тест Tedd 2026-12-25):
          // «Сделай пдф файл про криспр» показывал весь документ
          // простынёй в чате, а карточка готового PDF лежала в
          // самом конце после источников — до неё листать весь
          // текст. Документные сообщения (инструмент «Создание
          // документа», файловое намерение, готовая карточка)
          // показываются одной карточкой: заголовок, начало,
          // «Показать текст», строка файла; стоимость и источники
          // сразу под ней, тап — просмотрщик файла. Обычные длинные
          // ответы без файлового намерения не сворачиваются,
          // уточняющий вопрос (canvasCandidate == null) идёт
          // обычным текстом целиком. L59: стриминг документа сырой
          // текст не показывает вовсе (плашка ниже), карточка —
          // сразу итог по завершении, без сворачивания простыни.
          // L49-B7: сворачивается только документ, который сразу
          // запрашивали файлом (инструмент либо файловое намерение
          // в запросе). Обычный длинный ответ, которому потом
          // нажали «Сделать файлом», не сворачивается: ответ
          // остаётся целиком, компактная карточка файла — ниже
          // без повторения текста.
          final compactDocument = !liveStreaming &&
              canvasCandidate != null &&
              documentRequest &&
              message.content.trim().length > 700;

          return ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message.reasoning.isNotEmpty)
                  _Reasoning(
                    text: message.reasoning,
                    active: streaming && message.content.isEmpty,
                    p: p,
                    size: size,
                  ),
                ..._partsWidgets(p),
                // L36-one-card: документное сообщение — одна
                // карточка (заголовок, начало, «Показать текст»,
                // строка файла), тап открывает просмотрщик.
                // Короткий документ с готовым файлом — карточка
                // файла, тоже тап в просмотрщик.
                if (streamingDocument)
                  // L59: документ ещё пишется — компактный прогресс
                  // вместо сырого полного текста, который потом
                  // свернулся бы в карточку. Размышления выше видны
                  // как раньше; обычный ответ стримится текстом.
                  ThinkingIndicator(
                    key: const ValueKey('document_streaming_progress'),
                    p: p,
                    label: 'Готовлю документ...',
                  )
                else if (compactDocument)
                  DocumentFileCard(
                    message: message,
                    chatId: chatId,
                    candidate: canvasCandidate,
                    excerpt: compactDocumentExcerpt(canvasCandidate),
                    size: size,
                    // L59-6: раскрытый текст — чистый документ, а не
                    // сырой ответ: преамбула модели («В этом
                    // интерфейсе я не могу прикрепить готовый
                    // бинарный PDF… Сохраните код ниже») под
                    // карточкой не показывается.
                    expandedBuilder: () => _contentWidgets(
                        expandedDocumentText(canvasCandidate)),
                    onTapViewer: () =>
                        _openFileViewer(context, canvasCandidate),
                    onOpenCanvas: onOpenCanvas,
                    onRebuild: onRebuildFile,
                    unavailableFormat: showUnavailableFormat
                        ? message.requestedFileFormat
                        : null,
                  )
                else ...[
                  ..._contentWidgets(message.content),
                  if (!liveStreaming && message.generatedFile != null)
                    GeneratedFileCard(
                      message: message,
                      chatId: chatId,
                      onTap: () => _openFileViewer(
                        context,
                        canvasCandidate ?? _fallbackCandidate(),
                      ),
                      onOpenCanvas: onOpenCanvas,
                      onRebuild: onRebuildFile,
                    ),
                  if (showUnavailableFormat)
                    UnavailableFormatCard(
                      requestedFormat: message.requestedFileFormat,
                      onTap: () =>
                          _openFileViewer(context, canvasCandidate),
                    ),
                ],
                // L68: цена и источники — одна зона под ответом
                // (внешний макет, принят Tedd), а не две
                // отдельные строки. Карточка документа выше не
                // меняется.
                ..._answerMetaZone(p, context),
                if (thinking) ThinkingIndicator(p: p),
                if (!liveStreaming && message.content.isNotEmpty)
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        color: p.muted,
                        tooltip: 'Копировать',
                        icon: const Icon(Icons.copy_rounded),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: message.content));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Скопировано'),
                              duration: Duration(seconds: 1),
                            ),
                          );
                        },
                      ),
                      // L36: у сообщений с карточкой документа/файла
                      // иконка Canvas из строки уходит — на карточке
                      // явная кнопка «Открыть в Canvas». У обычных
                      // длинных ответов без карточки иконка остаётся
                      // быстрым входом в редактор.
                      if (onOpenCanvas != null &&
                          canvasCandidate != null &&
                          !compactDocument &&
                          message.generatedFile == null)
                        IconButton(
                          key: const ValueKey('canvas_open'),
                          visualDensity: VisualDensity.compact,
                          iconSize: 18,
                          color: p.muted,
                          tooltip: 'В Canvas',
                          icon: const Icon(Icons.dashboard_rounded),
                          onPressed: onOpenCanvas,
                        ),
                      // L34: страховка распознавания запроса файла —
                      // ответ уже написан, файл собирается из него
                      // локально выбором формата, без модели.
                      // L36: с готовой карточкой файла кнопка уходит —
                      // другой формат делается чипами в просмотрщике.
                      if (onMakeFile != null &&
                          canvasCandidate != null &&
                          message.generatedFile == null &&
                          !showUnavailableFormat)
                        TextButton.icon(
                          key: const ValueKey('make_file_open'),
                          style: TextButton.styleFrom(
                            foregroundColor: p.muted,
                            visualDensity: VisualDensity.compact,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          icon: const Icon(Icons.note_add_rounded, size: 17),
                          label: const Text('Сделать файлом'),
                          onPressed: () async {
                            final format =
                                await showGeneratedFileFormatSheet(
                              context,
                              type: canvasCandidate.type,
                              language: canvasCandidate.language,
                              contentType: canvasCandidate.contentType,
                            );
                            if (format != null) {
                              await onMakeFile!(format);
                            }
                          },
                        ),
                      _SpeakButton(message: message, p: p),
                      if (onRegenerate != null)
                        // L68: повтор подписан как платный — это
                        // новый запрос модели, а не бесплатное
                        // обновление.
                        TextButton.icon(
                          key: const ValueKey('regenerate_paid'),
                          style: TextButton.styleFrom(
                            foregroundColor: p.muted,
                            visualDensity: VisualDensity.compact,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: onRegenerate,
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                          label: const Text('Повторить · платно'),
                        ),
                    ],
                  ),
              ],
            ),
            ),
          );
        }

        // L8-select-all-white: «Выбрать всё» в чате затягивал экран
        // бледной полупрозрачной вуалью — выделением красился КАЖДЫЙ
        // параграф, а цвет брался системный дефолт
        // (TextSelectionTheme/DefaultSelectionStyle: полупрозрачный
        // бледно-серый/бледно-зелёный), который на плотном чате
        // визуально накрывает весь экран. Теперь каждое сообщение явно
        // задаёт цвет выделения из палитры приложения (акцент с малой
        // альфой): фон экрана не «белеет», текст читается, само
        // выделение и копирование работают как раньше. Живой тест:
        // test/l8_select_all_white_test.dart (L8-T-REPRO / L8-T-COPY).
        final interrupted = message.role != 'user' &&
            message.errorCode.trim() == 'interrupted';
        return DefaultSelectionStyle(
          selectionColor: p.accent.withValues(alpha: 0.2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildBody(),
              if (interrupted)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Container(
                    key: const ValueKey('message_interrupted'),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: p.accent.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.pause_circle_outline,
                            size: 20, color: p.accent),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            message.errorText.trim().isEmpty
                                ? 'Ответ прервался. Частичный текст '
                                    'сохранён.'
                                : message.errorText.trim(),
                            style: TextStyle(
                                fontSize: 13, color: p.muted),
                          ),
                        ),
                        if (onContinueInterrupted != null ||
                            onRegenerate != null)
                          TextButton(
                            key: const ValueKey(
                                'message_interrupted_continue'),
                            onPressed:
                                onContinueInterrupted ?? onRegenerate,
                            child: const Text('Продолжить'),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
        },
      ),
    );
  }

  /// L36-viewer: тап по карточке файла/документа открывает
  /// встроенный просмотрщик; правки в Canvas из него дожидаемся
  /// через onOpenCanvasAsync, конвертация обновляет карточку
  /// через onFileMetaChanged.
  void _openFileViewer(BuildContext context, CanvasCandidate candidate) {
    openGeneratedFileViewer(
      context,
      message: message,
      chatId: chatId,
      candidate: candidate,
      onOpenCanvas: onOpenCanvasAsync ??
          (onOpenCanvas == null
              ? null
              : () async => onOpenCanvas!()),
      onMetaChanged: onFileMetaChanged,
    );
  }

  /// Кандидат для короткого сообщения с готовым файлом, где порог
  /// Canvas не сработал: тип угадывается по формату файла, текст —
  /// сам ответ. Просмотрщик покажет файл карточки как есть.
  CanvasCandidate _fallbackCandidate() {
    final format = message.generatedFile?.format ?? 'md';
    final type = switch (format) {
      'html' => CanvasDocType.html,
      'md' || 'pdf' || 'txt' => CanvasDocType.markdown,
      _ => CanvasDocType.code,
    };
    return CanvasCandidate(
      type: type,
      language: type == CanvasDocType.code ? format : '',
      text: message.content,
      title: message.generatedFile?.fileName ?? 'Документ',
    );
  }

  /// Разбивает контент сообщения на обычный markdown и карточки файлов
  /// (блоки кода с именем файла: ```html name=index.html).
  List<Widget> _contentWidgets(String content) {
    if (content.trim().isEmpty) return const <Widget>[];
    final out = <Widget>[];
    for (final seg in splitFileBlocks(content, streaming: streaming)) {
      if (seg.isFile) {
        out.add(
          FileCard(
            fileName: seg.fileName,
            code: seg.code,
            lang: seg.lang,
            forming: seg.forming,
          ),
        );
      } else if (seg.text.trim().isNotEmpty) {
        out.add(RichMarkdown(seg.text, citationUrls: _sourceUrls()));
      }
    }
    return out.isEmpty
        ? <Widget>[RichMarkdown(content, citationUrls: _sourceUrls())]
        : out;
  }

  /// L68: одна зона «цена + источники» под ответом: подложка
  /// поверхности, цена строкой, источники чипом под ней внутри
  /// той же зоны. Пустая зона не рендерится.
  List<Widget> _answerMetaZone(Palette p, BuildContext context) {
    final cost = _costWidgets(p, context);
    final sources = _sourcesWidgets(p);
    if (cost.isEmpty && sources.isEmpty) return const <Widget>[];
    return <Widget>[
      Container(
        key: const ValueKey<String>('answer_meta_zone'),
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
        decoration: BoxDecoration(
          color: p.surface.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.divider),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ...cost,
            if (sources.isNotEmpty) ...[
              const SizedBox(height: 6),
              ...sources,
            ],
          ],
        ),
      ),
    ];
  }

  /// Строка стоимости под ответом: мелкая серая подпись. Приоритет —
  /// фактическая стоимость текстовых раундов (TextPart.cost из usage
  /// провайдера); если её нет, берётся стоимость медиа-генерации из
  /// ImagePart.cost / VideoPart.cost / AudioPart.cost (J1-media-cost:
  /// usage ответа задачи GET /v1/media/{id} доходит до UI — как у
  /// текстовых ответов; L10-audio-result-cost: аудио тоже медиа-часть).
  ///
  /// Сумма показывается только когда известна И стоимость (cost != null),
  /// И валюта (непустая [MessageCost.currency]), И включён тумблер
  /// «Показывать стоимость» (settings.showCost): неизвестная сумма не
  /// подменяется нулём, валюта — долларом; противоречивые раунды
  /// (разные валюты не складываются) показываются только счётчиками
  /// токенов.
  ///
  /// F3-cost-toggle: тумблер showCost гейтит ТОЛЬКО денежную сумму
  /// (hasAmount), а не всю строку. При выключенном тумблере счётчики
  /// токенов («N ток.») остаются видимыми, если они известны. Если
  /// известны только токены — строка показывается независимо от тумблера.
  /// Контракт F3 действует и для медиа-частей (J1).
  ///
  /// J1-T-COST-UNKNOWN: медиа-часть без cost (провайдер не прислал usage)
  /// показывает честную строку «Стоимость неизвестна» — без нуля и без
  /// падения. «Стоимость неизвестна» — не денежная сумма, тумблером
  /// showCost не гейтится.
  List<Widget> _costWidgets(Palette p, BuildContext context) {
    if (streaming) return const <Widget>[];

    // 1) Фактическая стоимость текстовых раундов (как раньше).
    MessageCost? cost;
    for (final part in message.parts) {
      if (part is TextPart && part.cost != null) {
        cost = part.cost;
        break;
      }
    }

    // 2) J1-media-cost: стоимость медиа-генерации
    // (ImagePart/VideoPart/AudioPart).
    var unknownMediaCost = false;
    if (cost == null) {
      for (final part in message.parts) {
        MessageCost? c;
        if (part is ImagePart) {
          c = part.cost;
        } else if (part is VideoPart) {
          c = part.cost;
        } else if (part is AudioPart) {
          c = part.cost;
        } else {
          continue;
        }
        if (c != null) {
          cost = c;
          break;
        }
        unknownMediaCost = true;
      }
    }

    if (cost == null) {
      if (!unknownMediaCost) return const <Widget>[];
      return <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            'Стоимость неизвестна',
            style: TextStyle(fontSize: 12, color: p.muted),
          ),
        ),
      ];
    }

    // После ранних return выше cost непременно не null — flow analysis
    // уже повышает тип; «!» лишний (unnecessary_non_null_assertion).
    final c = cost;
    final currency = c.currency.trim().toUpperCase();
    // «Суммы нет» — это null cost и/или пустая валюта, а не ноль.
    // F3-cost-toggle: выключенный тумблер showCost гейтит здесь —
    // только сумму, токены остаются.
    final hasAmount =
        settings.showCost && c.cost != null && currency.isNotEmpty;
    final tokens = c.totalTokens;
    final String text;
    if (hasAmount) {
      // L51: подтверждённый итог без «≈»/«от», частичный — «от X ₽»
      // (префикс в formatted), оценка — «≈ X ₽ (оценка)».
      final prefix = c.isEstimate ? '≈ ' : '';
      text = tokens > 0
          ? '$prefix${c.formatted} · $tokens ток.'
          : '$prefix${c.formatted}';
    } else if (settings.showCost && c.cost == null && !c.isEstimate) {
      // L51: платный ответ без суммы от провайдера — честно
      // «Стоимость неизвестна», а не только токены/молчание.
      text = tokens > 0
          ? 'Стоимость неизвестна · $tokens ток.'
          : 'Стоимость неизвестна';
    } else if (tokens > 0) {
      // Токены без суммы (либо сумма скрыта тумблером): только
      // счётчики, ничего не выдумываем.
      text = '$tokens ток.';
    } else {
      // Сумма скрыта тумблером (либо валюта неизвестна) и токенов нет:
      // показывать нечего.
      return const <Widget>[];
    }
    return <Widget>[
      Padding(
        padding: const EdgeInsets.only(top: 4),
        // L22: долгое нажатие на строку стоимости — диагностика
        // происхождения суммы (что ответил провайдер), без секретов.
        child: GestureDetector(
          onLongPress: () => showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Диагностика стоимости'),
              content: SelectableText(
                c.diagnostic.isNotEmpty
                    ? c.diagnostic
                    : 'Диагностика для этого ответа не записана '
                        '(ответ получен до обновления приложения).',
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          ),
          child: Text(
            text,
            style: TextStyle(fontSize: 12, color: p.muted),
          ),
        ),
      ),
    ];
  }

  /// Блок «Источники» под текстом ответа: компактный чип
  /// «Источники · N», нажатие раскрывает ссылки чипами с хостом;
  /// тап по ссылке открывает её во внешнем браузере. Во время
  /// стриминга блок не показывается — источники приходят в конце.
  /// URL источников из аннотаций провайдера, без дублей, по порядку:
  /// тот же порядок, что в чипах «Источники · N», на него ссылаются
  /// числовые цитаты [1], [2]… в тексте ответа.
  List<String> _sourceUrls() {
    final sources = <String>[];
    for (final part in message.parts) {
      if (part is TextPart) {
        for (final s in part.sources) {
          final t = s.trim();
          if (t.isNotEmpty && !sources.contains(t)) sources.add(t);
        }
      }
    }
    return sources;
  }

  List<Widget> _sourcesWidgets(Palette p) {
    if (streaming) return const <Widget>[];
    final sources = _sourceUrls();
    if (sources.isEmpty) return const <Widget>[];
    return <Widget>[_SourcesBlock(sources: sources, p: p)];
  }

  /// Открывает ссылку-источник во внешнем браузере. Ошибки (нет
  /// браузера, битая ссылка) молча игнорируются.
  static Future<void> _openSourceUrl(String url) => openExternalUrl(url);

  /// Части сообщения: изображение, видео (с воспроизведением),
  /// аудио (отдельная аудиокарточка без видеополотна), ожидающая
  /// асинхронная задача (прогресс + отмена + «Повторить») и ошибка.
  /// Текстовая часть не рендерится отдельно: текст уже входит в контент.
  /// UnknownPart — явная ветка (отдельный лист sealed-иерархии):
  /// часть неизвестного типа не рендерится (данные сохраняются при
  /// round-trip), но не «пролезает» в другие ветки под видом TextPart.
  List<Widget> _partsWidgets(Palette p) {
    final list = parts.isEmpty ? message.parts : parts;
    if (list.isEmpty) return const <Widget>[];
    final out = <Widget>[];
    for (final part in list) {
      switch (part) {
        case ImagePart():
          out.add(_PartImage(part: part, p: p));
        case AudioPart():
          out.add(AudioResultCard(part: part, palette: p));
        case VideoPart():
          out.add(_PartVideo(part: part));
        case PendingPart():
          out.add(_PartPending(
            part: part,
            p: p,
            onResume: onResumePendingJob,
            streaming: streaming,
          ));
        case ErrorPart():
          out.add(ErrorBubble(error: part.error, onRetry: onRegenerate));
        case UnknownPart():
          break;
        case TextPart():
          break;
      }
    }
    return out;
  }
}

/// L59-6: человеческий текст HTML-документа блоками тела:
/// head/style/script/noscript/svg выброшены целиком (раньше
/// excerpt просто срезал теги, и CSS из <style> — «@page { size:
/// A4; margin: 18mm… body { margin: 0; color…» — становился
/// описанием карточки гистонов, живой скриншот Tedd).
typedef _HtmlBlock = ({String text, int headingLevel, bool isListItem});

String _decodeHtmlEntities(String s) {
  var out = s
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&mdash;', '—')
      .replaceAll('&ndash;', '–')
      .replaceAll('&hellip;', '…');
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1) ?? '');
    return code == null ? m.group(0)! : String.fromCharCode(code);
  });
  // &amp; последним, чтобы не декодировать дважды.
  return out.replaceAll('&amp;', '&');
}

String _htmlInnerText(String html) => _decodeHtmlEntities(
      html
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'<[^>]+>'), ' '),
    ).replaceAll(RegExp(r'\s+'), ' ').trim();

List<_HtmlBlock> _htmlTextBlocks(String html) {
  var body = stripFilePrepNote(html);
  body = body.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), ' ');
  for (final tag in const <String>[
    'head',
    'style',
    'script',
    'noscript',
    'svg',
    'template',
    'iframe',
  ]) {
    body = body.replaceAll(
      RegExp('<$tag\\b[^>]*>.*?</$tag\\s*>',
          caseSensitive: false, dotAll: true),
      ' ',
    );
  }
  final bodyMatch = RegExp(r'<body\b[^>]*>(.*)</body\s*>',
          caseSensitive: false, dotAll: true)
      .firstMatch(body);
  if (bodyMatch != null) body = bodyMatch.group(1) ?? body;

  final blocks = <_HtmlBlock>[];
  final blockRe = RegExp(
    r'<(h[1-6]|p|li|blockquote|td|th|button|summary|figcaption|dt|dd)'
    r'\b[^>]*>(.*?)</\1\s*>',
    caseSensitive: false,
    dotAll: true,
  );
  for (final m in blockRe.allMatches(body)) {
    final tag = (m.group(1) ?? '').toLowerCase();
    final text = _htmlInnerText(m.group(2) ?? '');
    if (text.isEmpty) continue;
    blocks.add((
      text: text,
      headingLevel: tag.startsWith('h') ? int.parse(tag.substring(1)) : 0,
      isListItem: tag == 'li',
    ));
  }
  if (blocks.isEmpty) {
    // Тело без абзацных тегов (голые div/текст): теги срезаем,
    // style/script/head уже выброшены выше.
    final plain = _htmlInnerText(
      body.replaceAll(
        RegExp(r'</(div|section|article|main|tr)\s*>',
            caseSensitive: false),
        '\n',
      ),
    );
    if (plain.isNotEmpty) {
      blocks.add((text: plain, headingLevel: 0, isListItem: false));
    }
  }
  return blocks;
}

String _normalizeForTitleCompare(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[«»"“”]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim()
    .replaceAll(RegExp(r'[.:;…]+$'), '')
    .trim();

/// Отрывок не дублирует заголовок, уже показанный в шапке
/// карточки (заголовок кандидата может быть обрезан с «…»).
bool _duplicatesCardTitle(String text, String title) {
  final t = _normalizeForTitleCompare(text);
  final h = _normalizeForTitleCompare(title);
  if (t.isEmpty || h.isEmpty) return false;
  return t == h || t.startsWith('$h ') || h.startsWith('$t ');
}

/// Абзац, начинающийся с заголовка шапки и продолжающийся дальше,
/// не выбрасываем целиком: отрезаем только повтор заголовка.
String _stripTitlePrefix(String text, String title) {
  final t = text.trim();
  final h = title.trim().replaceAll(RegExp(r'…$'), '').trim();
  if (h.isEmpty || t.length <= h.length) return t;
  if (!t.toLowerCase().startsWith(h.toLowerCase())) return t;
  final rest = t.substring(h.length).replaceFirst(
        RegExp(r'^[\s—–\-.:;]+'),
        '',
      );
  return rest.length >= 20 ? rest : t;
}

String _capExcerpt(String joined) =>
    joined.length > 340 ? '${joined.substring(0, 340).trimRight()}…' : joined;

/// L35-compact-document + L59-6: описание карточки — человеческий
/// отрывок текста документа без кода, стилей и разметки.
/// HTML: текст тела (первый абзац и дальше), style/script/head
/// пропущены. Markdown: разметка снята, ограждённый код и
/// встроенные style/script не показываются. Код: только ведущий
/// комментарий/docstring, сам код в описание не идёт (нет
/// комментария — описания нет, карточка его просто не рисует).
/// Заголовок из шапки карточки в отрывке не дублируется.
@visibleForTesting
String compactDocumentExcerpt(CanvasCandidate candidate) {
  switch (candidate.type) {
    case CanvasDocType.html:
      final blocks = _htmlTextBlocks(candidate.text);
      final parts = <String>[];
      var length = 0;
      for (final block in blocks) {
        if (block.headingLevel > 0) continue;
        final text = _stripTitlePrefix(block.text, candidate.title);
        if (_duplicatesCardTitle(text, candidate.title)) continue;
        parts.add(text);
        length += text.length + 1;
        if (length > 320) break;
      }
      if (parts.isEmpty) {
        // Только заголовки: берём первый, не дублирующий шапку.
        for (final block in blocks) {
          if (_duplicatesCardTitle(block.text, candidate.title)) continue;
          parts.add(block.text);
          break;
        }
      }
      return _capExcerpt(parts.join(' '));
    case CanvasDocType.code:
      return _capExcerpt(_codeLeadingComment(candidate));
    case CanvasDocType.markdown:
      return _capExcerpt(_markdownExcerpt(candidate));
  }
}

String _markdownExcerpt(CanvasCandidate candidate) {
  final text = stripModelFilePreamble(candidate.text);
  final parts = <String>[];
  var length = 0;
  var inFence = false;
  var inStyleOrScript = false;
  for (final raw in text.split('\n')) {
    var line = raw.trim();
    if (line.startsWith('```') || line.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    final lower = line.toLowerCase();
    if (inStyleOrScript) {
      if (lower.contains('</style>') || lower.contains('</script>')) {
        inStyleOrScript = false;
      }
      continue;
    }
    if (lower.startsWith('<style') || lower.startsWith('<script')) {
      if (!lower.contains('</style>') && !lower.contains('</script>')) {
        inStyleOrScript = true;
      }
      continue;
    }
    if (line.isEmpty ||
        line.startsWith('#') ||
        RegExp(r'^\|?[\s:|-]+\|?$').hasMatch(line) ||
        // Строка CSS вне ограждения — не человеческий текст.
        RegExp(r'^@(page|media|font-face|keyframes)\b').hasMatch(line) ||
        RegExp(r'^[.#]?[a-zA-Z][\w-]*\s*\{[^}]*[;}]').hasMatch(line)) {
      continue;
    }
    line = _decodeHtmlEntities(line)
        .replaceFirst(RegExp(r'^>\s?'), '')
        .replaceFirst(RegExp(r'^[-*+]\s+'), '')
        .replaceFirst(RegExp(r'^\d+[.)]\s+'), '')
        .replaceAll(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), r'$1')
        .replaceAllMapped(
          RegExp(r'\[([^\]]+)\]\([^)]*\)'),
          (m) => m.group(1) ?? '',
        )
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'[*_`~]'), '')
        .replaceAll('|', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (line.isEmpty) continue;
    line = _stripTitlePrefix(line, candidate.title);
    if (_duplicatesCardTitle(line, candidate.title)) continue;
    parts.add(line);
    length += line.length + 1;
    if (length > 320) break;
  }
  return parts.join(' ');
}

/// Ведущий комментарий или docstring кода — единственная
/// человеческая часть кодового документа для описания карточки.
String _codeLeadingComment(CanvasCandidate candidate) {
  final lines = candidate.text.split('\n');
  final parts = <String>[];
  var i = 0;
  while (i < lines.length && lines[i].trim().isEmpty) {
    i++;
  }
  if (i < lines.length && lines[i].trim().startsWith('#!')) i++;
  var inBlockComment = false;
  String? docstringQuote;
  for (; i < lines.length; i++) {
    final line = lines[i].trim();
    if (docstringQuote != null) {
      final end = line.indexOf(docstringQuote);
      final chunk = end < 0 ? line : line.substring(0, end);
      if (chunk.trim().isNotEmpty) parts.add(chunk.trim());
      if (end >= 0) break;
      continue;
    }
    if (inBlockComment) {
      final end = line.indexOf('*/');
      var chunk = end < 0 ? line : line.substring(0, end);
      chunk = chunk.replaceFirst(RegExp(r'^\*+\s?'), '').trim();
      if (chunk.isNotEmpty) parts.add(chunk);
      if (end >= 0) break;
      continue;
    }
    if (line.isEmpty) {
      if (parts.isNotEmpty) break;
      continue;
    }
    if (line.startsWith('"""') || line.startsWith("'''")) {
      final quote = line.substring(0, 3);
      final rest = line.substring(3);
      final end = rest.indexOf(quote);
      if (end >= 0) {
        final chunk = rest.substring(0, end).trim();
        if (chunk.isNotEmpty) parts.add(chunk);
        break;
      }
      if (rest.trim().isNotEmpty) parts.add(rest.trim());
      docstringQuote = quote;
      continue;
    }
    if (line.startsWith('/*')) {
      var chunk = line.substring(2);
      final end = chunk.indexOf('*/');
      if (end >= 0) {
        chunk = chunk.substring(0, end).trim();
        if (chunk.isNotEmpty) parts.add(chunk);
        break;
      }
      chunk = chunk.replaceFirst(RegExp(r'^\*+\s?'), '').trim();
      if (chunk.isNotEmpty) parts.add(chunk);
      inBlockComment = true;
      continue;
    }
    final comment =
        RegExp(r'^(?://+|#+|--|<!--)\s?(.*)$').firstMatch(line);
    if (comment != null) {
      var chunk = (comment.group(1) ?? '').trim();
      chunk = chunk.replaceAll(RegExp(r'-->$'), '').trim();
      if (chunk.isNotEmpty) parts.add(chunk);
      continue;
    }
    break;
  }
  final joined = _stripTitlePrefix(
    parts.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim(),
    candidate.title,
  );
  if (_duplicatesCardTitle(joined, candidate.title)) return '';
  return joined;
}

/// L59-6: текст по «Показать текст» — чистый документ без
/// преамбулы модели вокруг него. Markdown — сам документ
/// (преамбула и примечание о подготовке уже срезаны), HTML —
/// человеческий текст тела с заголовками и списками, без
/// style/script/head и без исходного кода страницы, код — сам
/// код ограждённым блоком (он и есть документ).
@visibleForTesting
String expandedDocumentText(CanvasCandidate candidate) {
  switch (candidate.type) {
    case CanvasDocType.markdown:
      return stripModelFilePreamble(candidate.text);
    case CanvasDocType.html:
      final blocks = _htmlTextBlocks(candidate.text);
      if (blocks.isEmpty) return compactDocumentExcerpt(candidate);
      return blocks.map((block) {
        if (block.headingLevel > 0) {
          return '${'#' * block.headingLevel} ${block.text}';
        }
        return block.isListItem ? '- ${block.text}' : block.text;
      }).join('\n\n');
    case CanvasDocType.code:
      final lang =
          candidate.language.replaceAll(RegExp(r'[^A-Za-z0-9_+#.-]'), '');
      return '```$lang\n${candidate.text.trim()}\n```';
  }
}

/// L14: свёрнутые источники поиска под ответом.
class _SourcesBlock extends StatefulWidget {
  final List<String> sources;
  final Palette p;
  const _SourcesBlock({required this.sources, required this.p});

  @override
  State<_SourcesBlock> createState() => _SourcesBlockState();
}

class _SourcesBlockState extends State<_SourcesBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ActionChip(
          key: const ValueKey('l14_sources_toggle'),
          visualDensity: VisualDensity.compact,
          avatar: Icon(Icons.public, size: 15, color: p.accent),
          label: Text(
            'Источники · ${widget.sources.length}',
            style: TextStyle(fontSize: 12, color: p.text),
          ),
          onPressed: () => setState(() => _expanded = !_expanded),
        ),
        if (_expanded) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final url in widget.sources)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(Icons.public, size: 14, color: p.accent),
                  label: Text(
                    Uri.tryParse(url)?.host ?? url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.text),
                  ),
                  onPressed: () => MessageView._openSourceUrl(url),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Кнопка озвучки сообщения: запускает TTS, повторное нажатие — стоп.
class _SpeakButton extends StatelessWidget {
  final ChatMessage message;
  final Palette p;

  const _SpeakButton({required this.message, required this.p});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: ttsService.activeId,
      builder: (context, activeId, _) {
        final speaking = activeId == message.id;
        return IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          color: speaking ? p.accent : p.muted,
          tooltip: speaking ? 'Остановить озвучку' : 'Озвучить',
          icon: Icon(
            speaking
                ? Icons.volume_off_rounded
                : Icons.volume_up_rounded,
          ),
          onPressed: () =>
              ttsService.toggleSpeak(message.id, message.content),
        );
      },
    );
  }
}

class _Reasoning extends StatelessWidget {
  final String text;
  final bool active;
  final Palette p;
  final double size;

  const _Reasoning({
    required this.text,
    required this.active,
    required this.p,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        dense: true,
        iconColor: p.muted,
        collapsedIconColor: p.muted,
        expandedAlignment: Alignment.centerLeft,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Row(
          children: [
            Expanded(
              child: Text(
                active ? 'Думает…' : 'Размышления',
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
            ),
            // L27: копирование всего текста размышлений (просьба Tedd).
            IconButton(
              key: const ValueKey('l27_reasoning_copy'),
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              color: p.muted,
              tooltip: 'Скопировать размышления',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Размышления скопированы'),
                    duration: Duration(seconds: 1),
                  ),
                );
              },
            ),
          ],
        ),
        children: [
          Text(
            text,
            style: fontStyle(
              settings.bodyFont,
              size: size * 0.9,
              color: p.muted,
              height: settings.lineHeight,
            ),
          ),
        ],
      ),
    );
  }
}

/// Markdown на всю ширину, с учётом выбранных шрифтов, темы и размера.
class RichMarkdown extends StatelessWidget {
  final String data;

  /// URL источников для числовых цитат [1], [2]… (L27).
  final List<String> citationUrls;
  const RichMarkdown(
    this.data, {
    super.key,
    this.citationUrls = const <String>[],
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[settings, settings.fontSizeN]),
      builder: (context, _) {
        final p = settings.palette;
        final size = settings.fontSizeN.value;
        final body = fontStyle(
          settings.bodyFont,
          size: size,
          color: p.text,
          height: settings.lineHeight,
        );
        final mono = fontStyle(
          settings.codeFont,
          size: 13,
          color: p.text,
          height: 1.45,
        );
        return MarkdownBody(
          // F4-markdown: чиним «сломанные» пары `**` до разбора —
          // литеральные звёздочки не прорисовываются, а границы
          // жирного совпадают с маркерами (см. repairUnpairedEmphasis).
          data: repairUnpairedEmphasis(
            linkifyNumericCitations(data, citationUrls),
          ),
          // L27: без onTapLink ссылки в ответе были мёртвыми.
          onTapLink: (text, href, title) => openExternalUrl(href),
          fitContent: false,
          styleSheet: _sheet(p, body, mono, size),
          builders: <String, MarkdownElementBuilder>{
            'code': _CodeBuilder(p, mono),
          },
          imageBuilder: (Uri uri, String? title, String? alt) {
            return _MarkdownImage(uri: uri, alt: alt ?? '');
          },
        );
      },
    );
  }

  MarkdownStyleSheet _sheet(Palette p, TextStyle body, TextStyle mono, double size) {
    return MarkdownStyleSheet(
      p: body,
      pPadding: EdgeInsets.zero,
      h1: body.copyWith(fontSize: size * 1.5, fontWeight: FontWeight.w700, height: 1.3),
      h2: body.copyWith(fontSize: size * 1.3, fontWeight: FontWeight.w700, height: 1.3),
      h3: body.copyWith(fontSize: size * 1.15, fontWeight: FontWeight.w600, height: 1.3),
      h4: body.copyWith(fontWeight: FontWeight.w600),
      h5: body.copyWith(fontWeight: FontWeight.w600),
      h6: body.copyWith(fontWeight: FontWeight.w600),
      strong: body.copyWith(fontWeight: FontWeight.w700),
      em: body.copyWith(fontStyle: FontStyle.italic),
      a: body.copyWith(color: p.accent, decoration: TextDecoration.underline),
      code: mono.copyWith(
        backgroundColor: p.codeBg.withValues(alpha: 0.55),
        color: p.accent,
      ),
      codeblockPadding: EdgeInsets.zero,
      codeblockDecoration: const BoxDecoration(),
      blockquote: body.copyWith(color: p.muted),
      blockquotePadding: const EdgeInsets.only(left: 12),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: p.accent, width: 3)),
      ),
      listBullet: body,
      tableHead: body.copyWith(fontWeight: FontWeight.w700),
      tableBody: body,
      tableBorder: TableBorder.all(color: p.border),
      tableCellsPadding: const EdgeInsets.all(8),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.border)),
      ),
      blockSpacing: size * 0.7,
    );
  }
}

/// F4-markdown: чинит «сломанные» пары `**` в тексте ответа модели
/// перед рендером. Живой тест 2026-11-27 (сборка e1364fb, deepseek,
/// скриншоты 09:44/09:47): ответ показывал литеральные `**`
/// («…с файлами** — могу читать…») и неровный жирный (первое слово
/// обычным шрифтом, следующие — жирным). Так выглядит потеря ОДНОГО
/// маркера из пары: закрывающий `**` без открывающего рендерится
/// звёздочками текстом, ближайшая целая пара — жирным ровно по
/// маркерам. Парсер flutter_markdown_plus сам по себе корректен,
/// поэтому ремонт делается до разбора.
///
/// Что делает функция:
/// - не трогает корректные пары `**жирный**` (в том числе пары,
///   разбитые переносом строки внутри одного абзаца);
/// - удаляет ТОЛЬКО односторонние «потерянные» маркеры: закрывающий
///   без открывающего (`слово** `) и открывающий без закрывающего
///   (` **слово`) — вместо литеральных звёздочек остаётся чистый
///   текст, соседние корректные пары не затрагиваются;
/// - не трогает нейтральный контекст, где `**` может быть не маркером,
///   а текстом (возведение в степень: `2**3`, `2 ** 3`);
/// - не трогает inline-код (`` `...` ``) и fenced-блоки (``` ... ```);
/// - не трогает ряды из одной или трёх и более звёздочек (`*` и
///   `***` — курсив/жирный+курсив разбирает сам парсер).
String repairUnpairedEmphasis(String src) {
  if (!src.contains('**')) return src;
  final lines = src.split('\n');
  final out = <String>[];
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (line.trimLeft().startsWith('```')) {
      // Fenced-блок: копируем как есть до закрывающего забора.
      out.add(line);
      i++;
      while (i < lines.length) {
        out.add(lines[i]);
        final closing = lines[i].trimLeft().startsWith('```');
        i++;
        if (closing) break;
      }
      continue;
    }
    if (line.trim().isEmpty) {
      out.add(line);
      i++;
      continue;
    }
    // Абзац: подряд идущие непустые строки — внутри абзаца пара `**`
    // может разбиваться переносом строки, но пары не пересекают
    // пустую строку (правило CommonMark).
    final paragraph = <String>[];
    while (i < lines.length &&
        lines[i].trim().isNotEmpty &&
        !lines[i].trimLeft().startsWith('```')) {
      paragraph.add(lines[i]);
      i++;
    }
    out.add(_repairParagraphStars(paragraph.join('\n')));
  }
  return out.join('\n');
}

/// Чинит непарные `**` внутри одного абзаца.
String _repairParagraphStars(String text) {
  // Inline-код `...` защищаем плейсхолдерами: звёздочки внутри кода
  // не являются маркерами выделения.
  final codeSpans = <String>[];
  final marked = StringBuffer();
  var i = 0;
  while (i < text.length) {
    if (text[i] == '`') {
      final close = text.indexOf('`', i + 1);
      if (close > i) {
        marked.write('\uE000${codeSpans.length}\uE001');
        codeSpans.add(text.substring(i, close + 1));
        i = close + 1;
        continue;
      }
    }
    marked.write(text[i]);
    i++;
  }
  final s = marked.toString();

  // Позиции маркеров `**`: учитываются только ряды ровно из двух
  // звёздочек; `*` и `***` не трогаются.
  final markers = <int>[];
  for (var k = 0; k < s.length;) {
    if (s.codeUnitAt(k) == 0x2A) {
      var run = 0;
      while (k + run < s.length && s.codeUnitAt(k + run) == 0x2A) {
        run++;
      }
      if (run == 2) markers.add(k);
      k += run;
    } else {
      k++;
    }
  }

  final removed = _unpairedStarMarkers(s, markers);

  final res = StringBuffer();
  var copy = 0;
  while (copy < s.length) {
    if (removed.contains(copy)) {
      copy += 2; // маркер — ровно два символа
      continue;
    }
    if (s.codeUnitAt(copy) == 0xE000) {
      final close = s.indexOf('\uE001', copy);
      if (close > copy) {
        try {
          final n = int.parse(s.substring(copy + 1, close));
          if (n >= 0 && n < codeSpans.length) {
            res.write(codeSpans[n]);
            copy = close + 1;
            continue;
          }
        } on FormatException {
          // Чужой символ \uE000 в исходном тексте — пишем как есть.
        }
      }
    }
    res.write(s[copy]);
    copy++;
  }
  return res.toString();
}

/// Приближение алгоритма разбора выделения CommonMark: маркеры `**`
/// парсятся слева направо со стеком открывающих; лишние односторонние
/// маркеры помечаются к удалению.
Set<int> _unpairedStarMarkers(String text, List<int> markers) {
  final stack = <int>[];
  final strays = <int>{};
  for (final pos in markers) {
    final canClose =
        pos > 0 && !_isStarWhitespace(text.codeUnitAt(pos - 1));
    final after = pos + 2;
    final canOpen =
        after < text.length && !_isStarWhitespace(text.codeUnitAt(after));
    if (canClose && stack.isNotEmpty) {
      stack.removeLast();
    } else if (canOpen) {
      stack.add(pos);
    } else if (canClose) {
      // Закрывающий маркер без пары: открывающий «потерялся»
      // (живой сценарий: «…с файлами** — могу читать…»).
      strays.add(pos);
    }
    // Ни открыть, ни закрыть (например `2 ** 3`): оставляем — это
    // может быть осмысленный текст, а не маркер выделения.
  }
  for (final pos in stack) {
    final canClose = pos > 0 &&
        !_isStarWhitespace(text.codeUnitAt(pos - 1));
    // Незакрытый открывающий убираем, только если он односторонний:
    // двусторонний (`2**3`) может быть осмысленным текстом.
    if (!canClose) strays.add(pos);
  }
  return strays;
}

/// Пробельные символы для правил фланкинга маркеров (юникод-пробелы:
/// пробел, таб, переводы строк, NBSP).
bool _isStarWhitespace(int code) =>
    code == 0x20 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0D ||
    code == 0x0C ||
    code == 0xA0;

class _CodeBuilder extends MarkdownElementBuilder {
  final Palette p;
  final TextStyle mono;
  _CodeBuilder(this.p, this.mono);

  @override
  Widget? visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    final cls = element.attributes['class'];
    final text = element.textContent;
    final isBlock = cls != null || text.trimRight().contains('\n');
    if (!isBlock) return null; // обычный инлайн-код

    final lang =
        (cls != null && cls.startsWith('language-')) ? cls.substring(9) : '';
    final code = text.endsWith('\n') ? text.substring(0, text.length - 1) : text;
    return _CodeBlock(code: code, lang: lang, p: p, mono: mono);
  }
}

String _normalizeLang(String l) {
  final x = l.toLowerCase().trim();
  const alias = {
    'py': 'python',
    'js': 'javascript',
    'ts': 'typescript',
    'sh': 'bash',
    'shell': 'bash',
    'zsh': 'bash',
    'yml': 'yaml',
    'html': 'xml',
    'c++': 'cpp',
    'kt': 'kotlin',
    'rs': 'rust',
    'md': 'markdown',
  };
  const known = {
    'python', 'dart', 'javascript', 'typescript', 'java', 'kotlin', 'bash',
    'json', 'yaml', 'xml', 'css', 'sql', 'cpp', 'c', 'go', 'rust',
    'markdown', 'swift', 'php', 'ruby', 'ini', 'diff',
  };
  final y = alias[x] ?? x;
  return known.contains(y) ? y : 'plaintext';
}

class _CodeBlock extends StatelessWidget {
  final String code;
  final String lang;
  final Palette p;
  final TextStyle mono;

  const _CodeBlock({
    required this.code,
    required this.lang,
    required this.p,
    required this.mono,
  });

  @override
  Widget build(BuildContext context) {
    final base = p.isDark ? atomOneDarkTheme : githubTheme;
    final theme = Map<String, TextStyle>.from(base);
    theme['root'] = (base['root'] ?? const TextStyle())
        .copyWith(backgroundColor: Colors.transparent);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: p.codeBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 0),
            // L10-settings-cards-fix (лог CI run 49286956617, шаг Run
            // tests: «A RenderFlex overflowed by 22 pixels on the right»
            // у этого Row на экране 360 при textScale 1.6): текст языка —
            // негибкий ребёнок Row, а Spacer не даёт гибкости против
            // минимальных intrinsic-размеров детей. Текст языка сделан
            // гибким (Expanded + ellipsis), Spacer убран. На обычной
            // ширине геометрия прежняя: Expanded получает ровно остаток
            // после кнопки, короткий язык отрисовывается как раньше;
            // кнопка «Копировать» сохраняет размер и доступность.
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    lang.isEmpty ? 'код' : lang,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.muted, fontSize: 12),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Код скопирован'),
                        duration: Duration(seconds: 1),
                      ),
                    );
                  },
                  icon: Icon(Icons.copy_rounded, size: 14, color: p.muted),
                  label: Text(
                    'Копировать',
                    style: TextStyle(color: p.muted, fontSize: 12),
                  ),
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: HighlightView(
              code,
              language: _normalizeLang(lang),
              theme: theme,
              textStyle: mono,
            ),
          ),
        ],
      ),
    );
  }
}

/// Изображение внутри markdown-ответа: локальный файл (file://, как
/// сохраняет ImagesApiExecutor) либо сетевая ссылка. Ошибка загрузки
/// показывается аккуратной заглушкой, сообщение не ломается.
class _MarkdownImage extends StatefulWidget {
  final Uri uri;
  final String alt;

  const _MarkdownImage({required this.uri, required this.alt});

  @override
  State<_MarkdownImage> createState() => _MarkdownImageState();
}

class _MarkdownImageState extends State<_MarkdownImage> {
  bool _externalApproved = false;

  Uri get uri => widget.uri;
  String get alt => widget.alt;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final Widget image;
        if (uri.scheme == 'file') {
          // L52: только файлы из папок приложения.
          image = isRegisteredLocalImagePath(uri.toFilePath())
              ? Image.file(
                  File(uri.toFilePath()),
                  width: double.infinity,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => _placeholder(p),
                )
              : _placeholder(p);
        } else if (isExternalImageUri(uri) && !_externalApproved) {
          // L52: внешняя картинка не грузится молча.
          image = ExternalImageConsent(
            uri: uri,
            alt: alt,
            muted: p.muted,
            onLoad: () => setState(() => _externalApproved = true),
          );
        } else {
          // F1-retry-resume: сетевые URL грузятся с повторной загрузкой
          // (DNS/таймаут — временно), а НЕ с новой генерацией.
          image = _RetryableNetworkImage(url: uri.toString(), p: p);
        }
        final src = uri.toString();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Stack(
              children: [
                GestureDetector(
                  // J5-image-viewer: ключ — точка тапа в живых тестах.
                  key: const ValueKey('markdown_image_tap'),
                  onTap: () => _openFullscreenImage(context, src),
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 420),
                    color: p.codeBg,
                    child: image,
                  ),
                ),
                _ImageActions(source: src, p: p),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _placeholder(Palette p) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Text(
        'Не удалось загрузить изображение',
        textAlign: TextAlign.center,
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
    );
  }
}

/// Изображение из части сообщения: локальный файл, https-ссылка либо
/// data URL. Стиль повторяет изображения в markdown-ответах:
/// та же рамка, радиус 14, фон codeBg и предел высоты 420.
class _PartImage extends StatelessWidget {
  final ImagePart part;
  final Palette p;

  const _PartImage({required this.part, required this.p});

  @override
  Widget build(BuildContext context) {
    final src = part.isLocal ? (part.localPath ?? '') : (part.remoteUrl ?? '');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Stack(
          children: [
            GestureDetector(
              // J5-image-viewer: ключ — точка тапа в живых тестах.
              key: const ValueKey('part_image_tap'),
              onTap: () => _openFullscreenImage(context, src),
              child: Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 420),
                color: p.codeBg,
                child: _image(),
              ),
            ),
            _ImageActions(source: src, p: p),
          ],
        ),
      ),
    );
  }

  Widget _image() {
    if (part.isLocal) {
      return Image.file(
        File(part.localPath ?? ''),
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _fallback,
      );
    }
    final url = (part.remoteUrl ?? '').trim();
    if (url.startsWith('data:image')) {
      final comma = url.indexOf(',');
      if (comma >= 0 && comma + 1 < url.length) {
        try {
          final bytes = base64Decode(url.substring(comma + 1));
          return Image.memory(
            bytes,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _fallback,
          );
        } catch (_) {
          return _fallback;
        }
      }
      return _fallback;
    }
    if (url.isEmpty) return _fallback;
    // F1-retry-resume: ссылка на картинку может быть временно
    // недоступна (DNS/таймаут) — повторная ЗАГРУЗКА того же URL
    // с нарастающей паузой, а не новая генерация.
    return _RetryableNetworkImage(url: url, p: p);
  }

  Widget get _fallback => Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          'Не удалось загрузить изображение',
          textAlign: TextAlign.center,
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
      );
}

/// Сетевое изображение с повторной ЗАГРУЗКОЙ (F1-retry-resume, п.3):
/// опрос задачи завершился (completed), но сам URL картинки временно
/// недоступен (DNS/таймаут/обрыв). Карточка НЕ запускает новую генерацию —
/// только повторную ЗАГРУЗКУ ТОГО ЖЕ URL с нарастающей паузой
/// (2/4/8/15/30/60/120 секунд) и кнопкой ручного повтора. Когда сеть
/// восстанавливается, картинка появляется сама — без нового списания.
///
/// J5-image-viewer (без мерцания): после УСПЕШНОЙ загрузки кадр
/// удерживается в статическом LRU-реестре [_heldFrames] (keepAlive-хэндл
/// ImageCache + «фантомный» слушатель). Пока счётчик слушателей
/// completer'а не опускается до нуля, ImageCache продолжает считать кадр
/// «живым» и возвращает его при повторном resolve того же URL без
/// повторной загрузки — документированное поведение ImageCache
/// («live» = listeners never dropped to zero; clear() живые ссылки не
/// трогает). Поэтому перестройка чата / уход на другую вкладку и возврат
/// больше НЕ вызывают исчезновения картинки на ~1 с (J5-T-NO-FLICKER).
/// Evict при [_retry] сохраняется ТОЛЬКО для неудачной загрузки (и
/// предваряется снятием удержания), так что ретрай F1 по-прежнему идёт
/// в сеть.
class _RetryableNetworkImage extends StatefulWidget {
  final String url;
  final Palette p;

  /// Режим вписывания: cover — как в чате (по умолчанию), contain —
  /// в полноэкранном просмотре (F5-image-load).
  final BoxFit fit;

  const _RetryableNetworkImage({
    required this.url,
    required this.p,
    this.fit = BoxFit.cover,
  });

  @override
  State<_RetryableNetworkImage> createState() =>
      _RetryableNetworkImageState();
}

class _RetryableNetworkImageState extends State<_RetryableNetworkImage> {
  static const List<Duration> _backoff = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
  ];

  /// J5-image-viewer: не более стольких удержанных кадров.
  static const int _maxHeldFrames = 24;

  /// URL -> удержанный успешный кадр (см. [_HeldFrame]).
  static final Map<String, _HeldFrame> _heldFrames =
      <String, _HeldFrame>{};

  int _attempt = 0;
  bool _scheduled = false;
  Timer? _timer;

  ImageStream? _frameStream;
  ImageStreamListener? _frameListener;

  @override
  void dispose() {
    _detachFrameStream();
    _timer?.cancel();
    super.dispose();
  }

  /// Удерживает успешный кадр (J5-image-viewer): keepAlive-хэндл
  /// запрещает утилизацию completer'а, а «фантомный» слушатель держит
  /// счётчик слушателей выше нуля, чтобы ImageCache продолжал считать
  /// кадр «живым» и при повторном resolve того же URL возвращал его
  /// БЕЗ повторной загрузки. Реестр ограничен LRU [_maxHeldFrames].
  static void _holdFrame(String url, ImageStreamCompleter completer) {
    final _HeldFrame? existing = _heldFrames.remove(url);
    if (existing != null && identical(existing.completer, completer)) {
      _heldFrames[url] = existing; // LRU-обновление без пересоздания.
      return;
    }
    existing?.dispose();

    final ImageStreamCompleterHandle handle = completer.keepAlive();
    final ImageStreamListener keeper = ImageStreamListener(
      (ImageInfo _, bool __) {},
      onError: (Object _, StackTrace? __) {},
    );
    completer.addListener(keeper);

    _heldFrames[url] = _HeldFrame(completer, handle, keeper);
    while (_heldFrames.length > _maxHeldFrames) {
      final String oldest = _heldFrames.keys.first;
      _heldFrames.remove(oldest)?.dispose();
    }
  }

  /// Снимает удержание кадра для URL (перед evict при ретрае).
  static void _releaseFrame(String url) {
    _heldFrames.remove(url)?.dispose();
  }

  void _detachFrameStream() {
    final ImageStream? stream = _frameStream;
    final ImageStreamListener? listener = _frameListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _frameStream = null;
    _frameListener = null;
  }

  /// Резолвит ТОТ ЖЕ NetworkImage-провайдер, что использует
  /// Image.network ниже (тот же ключ кэша), и слушает его: при первом
  /// успешно загруженном кадре кадр удерживается (см. [_holdFrame]).
  void _attachFrameStream() {
    final ImageStream stream = NetworkImage(widget.url)
        .resolve(createLocalImageConfiguration(context));
    if (identical(stream, _frameStream)) return;
    _detachFrameStream();
    _frameStream = stream;
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        final ImageStreamCompleter? completer = stream.completer;
        if (completer != null) _holdFrame(widget.url, completer);
      },
      onError: (Object error, StackTrace? stackTrace) {},
    );
    _frameListener = listener;
    stream.addListener(listener);
  }

  void _retry() {
    _timer?.cancel();
    _scheduled = false;
    // Снимаем своё удержание ДО evict. Кэш изображений мог запомнить
    // неудачную загрузку: выталкиваем запись (includeLive снимает и
    // live-трекинг неудавшейся загрузки), чтобы повтор действительно
    // пошёл в сеть — F1-retry-resume сохраняется.
    _releaseFrame(widget.url);
    try {
      PaintingBinding.instance.imageCache.evict(NetworkImage(widget.url));
    } catch (_) {}
    if (mounted) setState(() => _attempt++);
  }

  /// Планирует автоматический повтор; вызывается из errorBuilder
  /// (фаза build), поэтому только таймер — без setState.
  void _scheduleAutoRetry() {
    if (_scheduled) return;
    _scheduled = true;
    final delay = _backoff[_attempt.clamp(0, _backoff.length - 1)];
    _timer = Timer(delay, _retry);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    _attachFrameStream();
    return Image.network(
      // Уникальный ключ попытки: после повтора виджет пересоздаётся
      // и загрузка идёт заново.
      widget.url,
      key: ValueKey('${widget.url}#$_attempt'),
      width: double.infinity,
      fit: widget.fit,
      errorBuilder: (_, __, ___) {
        _scheduleAutoRetry();
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Не удалось загрузить изображение',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Повторить загрузку'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Удержанный успешный кадр (J5-image-viewer): completer загруженной
/// картинки + keepAlive-хэндл + «фантомный» слушатель, который не даёт
/// счётчику слушателей упасть до нуля (иначе ImageCache перестаёт
/// считать кадр живым и повторный resolve уходит в сеть — мерцание).
class _HeldFrame {
  _HeldFrame(this.completer, this.handle, this.keeper);

  final ImageStreamCompleter completer;
  final ImageStreamCompleterHandle handle;
  final ImageStreamListener keeper;

  void dispose() {
    completer.removeListener(keeper);
    handle.dispose();
  }
}

/// Оверлей-кнопки изображения в чате: «Скачать» (сохраняет с
/// регистрацией в системной галерее — J3-download-mediastore) и
/// «В галерею» (внутренняя галерея артефактов).
class _ImageActions extends StatelessWidget {
  final String source;
  final Palette p;

  const _ImageActions({required this.source, required this.p});

  void _openGallery(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const ArtifactsGalleryScreen(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 6,
      right: 6,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (source.trim().isNotEmpty)
            _circleButton(
              tooltip: 'Скачать',
              icon: Icons.download,
              onTap: () => saveChatImageToDevice(context, source),
            ),
          const SizedBox(width: 6),
          _circleButton(
            tooltip: 'В галерею',
            icon: Icons.photo_library,
            onTap: () => _openGallery(context),
          ),
        ],
      ),
    );
  }

  Widget _circleButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(
        side: BorderSide(color: Colors.white24, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Tooltip(
          message: tooltip,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(icon, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// Открывает полноэкранный просмотр изображения (J5-image-viewer):
/// общий FullscreenImageViewer — чёрный фон, картинка по центру с
/// fit contain, pinch-zoom и двойной тап зум (in ~2x / out к fit).
void _openFullscreenImage(BuildContext context, String source) {
  final s = source.trim();
  if (s.isEmpty) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (ctx) => FullscreenImageViewer(
        actions: [
          IconButton(
            tooltip: 'Скачать',
            icon: const Icon(Icons.download),
            onPressed: () => saveChatImageToDevice(ctx, s),
          ),
        ],
        child: _buildFullscreenImageWidget(s),
      ),
    ),
  );
}

Widget _buildFullscreenImageWidget(String s) {
  if (s.startsWith('data:image')) {
    final comma = s.indexOf(',');
    if (comma >= 0 && comma + 1 < s.length) {
      try {
        return Image.memory(
          base64Decode(s.substring(comma + 1)),
          fit: BoxFit.contain,
        );
      } catch (_) {}
    }
  }
  if (s.startsWith('http://') || s.startsWith('https://')) {
    // F5-image-load: полноэкранный просмотр тоже использует повторную
    // ЗАГРУЗКУ того же URL (_RetryableNetworkImage из F1), а не новую
    // генерацию — без дублирования логики повтора.
    return _RetryableNetworkImage(
      url: s,
      p: settings.palette,
      fit: BoxFit.contain,
    );
  }
  final path = s.startsWith('file://')
      ? Uri.parse(s).toFilePath()
      : s.replaceFirst(RegExp(r'^file://'), '');
  return Image.file(File(path), fit: BoxFit.contain);
}

/// Физически сохраняет изображение и регистрирует его в системной
/// галерее (MediaStore) — J3-download-mediastore: раньше байты писались
/// raw-файлом в Downloads без уведомления MediaStore, и галерея системы
/// файл не показывала. Теперь приоритет — insert в MediaStore (gal);
/// при недоступной галерее — прежние фолбэки (Downloads/FilePicker/
/// path_provider) и честное сообщение «в галерею не добавлено».
Future<void> saveChatImageToDevice(BuildContext context, String source) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  try {
    final s = source.trim();
    final Uint8List bytes;
    if (s.startsWith('data:')) {
      final idx = s.indexOf(',');
      if (idx < 0) throw const FormatException('bad data url');
      bytes = base64Decode(s.substring(idx + 1));
    } else if (s.startsWith('http://') || s.startsWith('https://')) {
      final resp = await http
          .get(Uri.parse(s))
          .timeout(const Duration(seconds: 60));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('HTTP ${resp.statusCode}');
      }
      bytes = resp.bodyBytes;
    } else {
      final path = s.startsWith('file://')
          ? Uri.parse(s).toFilePath()
          : s.replaceFirst(RegExp(r'^file://'), '');
      bytes = await File(path).readAsBytes();
    }
    if (bytes.isEmpty) throw Exception('Пустой файл');

    final fileName =
        'img_${DateTime.now().millisecondsSinceEpoch}${_imageExtFor(s)}';

    final res = await saveImageBytesToDevice(
      bytes: bytes,
      fileName: fileName,
    );
    if (!res.saved) throw Exception('Сохранение не удалось');
    snack(res.inGallery
        ? 'Изображение сохранено в галерею: $fileName'
        : 'Изображение сохранено: $fileName (в галерею не добавлено)');
  } catch (_) {
    snack('Не удалось сохранить изображение');
  }
}

/// Расширение файла по источнику (data URL, путь либо ссылка).
String _imageExtFor(String source) {
  final clean = source.split('?').first.toLowerCase();
  for (final e in const ['.png', '.jpg', '.jpeg', '.webp', '.gif']) {
    if (clean.endsWith(e)) return e == '.jpeg' ? '.jpg' : e;
  }
  if (source.startsWith('data:image/')) {
    final mime = source
        .substring('data:image/'.length)
        .split(';')
        .first;
    if (mime.contains('jpeg')) return '.jpg';
    if (mime.contains('webp')) return '.webp';
    if (mime.contains('gif')) return '.gif';
  }
  return '.png';
}

/// Видео из части сообщения: единый видеоплеер приложения
/// (G1-video-player). Тап — play/pause; полоса перемотки со временем,
/// звук/без звука, кнопка «На весь экран», повтор после конца,
/// скачивание и шаринг — всё внутри VideoPlayerCard. Один код с
/// галереей и полноэкранным режимом (см. video_player_card.dart).
class _PartVideo extends StatelessWidget {
  final VideoPart part;

  const _PartVideo({required this.part});

  @override
  Widget build(BuildContext context) {
    final src = part.isLocal ? (part.localPath ?? '') : (part.remoteUrl ?? '');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: VideoPlayerCard(source: src),
    );
  }
}

/// Ожидающая часть: индикация асинхронной задачи (генерация видео или
/// изображения) и кнопка отмены по jobId. Стиль карточки — как у
/// VideoPart. Когда провайдер не сообщил числовой прогресс
/// (PendingPart.indeterminate == true), показывается неопределённая
/// индикация (вращающийся индикатор, подпись «в процессе…»), а не
/// выдуманный процент (R6, п.8). При наличии диагностики задачи
/// (debugSnippets либо debugLogPath) под прогрессом показывается
/// сворачиваемый блок отладки: последние события моноширинным шрифтом,
/// путь JSONL-лога и кнопка копирования.
///
/// L2-image-pending-indicator: иконка и подпись зависят от типа
/// ожидающей задачи — «Создание изображения»/«Генерация изображения»
/// рисуют иконку картинки (image_outlined), остальное (видео, медиа
/// инструментов) — иконку видео (movie_outlined). PendingPart не хранит
/// тип явно, поэтому тип различается по имени части; для части с пустым
/// именем сохраняется прежнее поведение видео (иконка movie + подпись
/// «Генерация видео»).
///
/// I2-image-restore-chat: у зависшей карточки ожидания (PendingPart
/// с jobId, без ошибки) появляется «Повторить» — возобновление опроса
/// ТОЙ ЖЕ задачи ([MessageView.onResumePendingJob]) без нового POST
/// и без новой оплаты. Во время активной генерации (streaming) кнопка
/// скрыта.
///
/// L7-composer-chips-icons: иконка типа задачи внутри кружка прогресса
/// увеличена 18 -> 24 (скриншот 34197: иконка была заметно мельче
/// соседних элементов панели).
class _PartPending extends StatelessWidget {
  final PendingPart part;
  final Palette p;

  /// Возобновление задачи по jobId (см. док-комментарий класса).
  final ValueChanged<String>? onResume;

  /// true — генерация активно идёт, кнопка «Повторить» скрыта.
  final bool streaming;

  const _PartPending({
    required this.part,
    required this.p,
    this.onResume,
    this.streaming = false,
  });

  /// Есть ли отладочные данные для показа.
  bool get _hasDebug =>
      (part.debugSnippets != null && part.debugSnippets!.isNotEmpty) ||
      part.debugLogPath != null;

  /// Иконка по типу ожидающей задачи (см. док-комментарий класса).
  static IconData _iconFor(PendingPart part) {
    final n = part.name.trim().toLowerCase();
    if (n.contains('изображен') ||
        n.contains('image') ||
        n.contains('картин')) {
      return Icons.image_outlined;
    }
    if (n.contains('озвуч') ||
        n.contains('аудио') ||
        n.contains('audio')) {
      return Icons.audiotrack_rounded;
    }
    return Icons.movie_outlined;
  }

  /// Сниппет для показа: обрезается до 500 символов.
  static String _clipSnippet(String s) {
    final t = s.trim();
    return t.length > 500 ? '${t.substring(0, 500)}…' : t;
  }

  @override
  Widget build(BuildContext context) {
    final p = this.p;
    final indeterminate = part.indeterminate;
    final pct = part.progress.clamp(0.0, 100.0);
    final resumeCallback = onResume;
    final resumeVisible = !streaming &&
        resumeCallback != null &&
        part.jobId.trim().isNotEmpty;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 42,
                height: 42,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox(
                      width: 42,
                      height: 42,
                      child: CircularProgressIndicator(
                        value: (indeterminate || pct <= 0) ? null : pct / 100,
                        strokeWidth: 3,
                        color: p.accent,
                      ),
                    ),
                    // L7: иконка типа задачи в кружке прогресса
                    // увеличена 18 -> 24.
                    Icon(_iconFor(part), size: 24, color: p.accent),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      part.name.trim().isEmpty ? 'Генерация видео' : part.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // Неопределённая индикация вместо выдуманного процента.
                      indeterminate ? 'в процессе…' : '${pct.toStringAsFixed(0)}%',
                      style: TextStyle(fontSize: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
              if (part.jobId.trim().isNotEmpty)
                IconButton(
                  tooltip: 'Отменить',
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  icon: Icon(Icons.close_rounded, size: 20, color: p.muted),
                  onPressed: () => AsyncJobExecutor.cancelJob(part.jobId),
                ),
            ],
          ),
          if (resumeVisible)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('pending_resume_${part.jobId}'),
                  onPressed: () => resumeCallback(part.jobId),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Повторить'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ),
          if (_hasDebug) _debugTile(context, p),
        ],
      ),
    );
  }

  /// Сворачиваемый блок отладки: сниппеты моноширинным шрифтом
  /// (до 500 символов каждый), путь debug-файла и кнопка копирования
  /// всего сразу в буфер обмена одним тапом.
  Widget _debugTile(BuildContext context, Palette p) {
    final snippets = part.debugSnippets ?? const <String>[];
    final path = part.debugLogPath ?? '';
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        initiallyExpanded: false,
        iconColor: p.muted,
        collapsedIconColor: p.muted,
        expandedAlignment: Alignment.centerLeft,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(
          'Показать отладочную информацию',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.muted, fontSize: 13),
        ),
        trailing: IconButton(
          tooltip: 'Копировать отладку',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          icon: Icon(Icons.copy_rounded, size: 18, color: p.muted),
          onPressed: () {
            Clipboard.setData(
              ClipboardData(text: '${snippets.join('\n')}\n$path'),
            );
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Отладка скопирована'),
                duration: Duration(seconds: 1),
              ),
            );
          },
        ),
        children: [
          SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final s in snippets)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      _clipSnippet(s),
                      style: TextStyle(
                        fontFamily: 'JetBrains Mono',
                        fontFamilyFallback: const ['monospace'],
                        fontSize: 11,
                        height: 1.45,
                        color: p.text,
                      ),
                    ),
                  ),
                if (path.isNotEmpty)
                  Text(
                    'Файл: $path',
                    style: TextStyle(
                      fontFamily: 'JetBrains Mono',
                      fontFamilyFallback: const ['monospace'],
                      fontSize: 10.5,
                      color: p.muted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
