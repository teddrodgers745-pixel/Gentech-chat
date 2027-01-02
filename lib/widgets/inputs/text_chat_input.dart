// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../app_state.dart';
import '../../core/models/active_model_capabilities.dart';
import '../../core/search/search_controller.dart';
import '../../core/search/search_strategy.dart';
import '../../core/utils/reasoning_mapper.dart';
import '../../features/canvas/document_types.dart';
import '../../features/composer/chat_tools.dart';
import '../../features/composer/widgets/reasoning_sheet.dart';
import '../../models/model_config.dart';
import '../../screens/settings_screen.dart';
import '../../theme.dart';

/// Панель текстового ввода чата: капсула с полем сообщения,
/// капсулами мышления и поиска, микрофоном, скрепкой и кнопкой отправки.
class TextChatInput extends StatefulWidget {
  final TextModelConfig config;

  /// Возможности активной модели (vision, reasoning, параметры генерации).
  final ActiveModelCapabilities capabilities;
  final TextEditingController? controller;
  final bool streaming;

  /// Устаревшее поле (H3-reasoning-catalog): бинарный/интовый уровень
  /// больше НЕ используется — капсула «Мышление» берёт уровни напрямую
  /// из [ActiveModelCapabilities.reasoningLevels] (список строк каталога
  /// в исходном порядке). Оставлено для совместимости вызова из
  /// AdaptiveChatInputBar/chat_screen.
  final int reasoningLevel;

  /// Устаревший колбэк (H3-reasoning-catalog): НЕ вызывается. Бинарный
  /// переключатель off/high в нём усекал каталог до 2 уровней; тап по
  /// капсуле теперь циклит ровно по capabilities.reasoningLevels.
  final VoidCallback? onCycleReasoning;
  final VoidCallback? onToggleSearch;
  final VoidCallback? onToggleMic;
  final VoidCallback? onAttach;
  final VoidCallback? onSend;
  final VoidCallback? onStop;

  /// Есть ли вложения в обработке: кнопка «Отправить» неактивна.
  final bool attachmentsBusy;

  const TextChatInput({
    super.key,
    this.config = const TextModelConfig(),
    required this.capabilities,
    this.controller,
    this.streaming = false,
    this.reasoningLevel = 0,
    this.onCycleReasoning,
    this.onToggleSearch,
    this.onToggleMic,
    this.onAttach,
    this.onSend,
    this.onStop,
    this.attachmentsBusy = false,
  });

  @override
  State<TextChatInput> createState() => _TextChatInputState();
}

class _TextChatInputState extends State<TextChatInput> {
  TextEditingController? _internalController;

  /// Фокус поля сообщения: капсула подсвечивает обводку акцентом.
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  static const double _radius = 24;

  /// L18-reasoning-colors: у каждого уровня свой различимый цвет
  /// (решение Tedd после L17: меняющиеся цвета вернуть), кроме
  /// Minimal — он остаётся нейтральным тёплым как в L17. Medium
  /// золотой, не зелёный (просьба Tedd поменять цвет иконки).
  /// Ключ — значение каталога как есть, включая none/minimal.
  static const Map<String, Color> _reasoningFills = <String, Color>{
    'off': Color(0xFF3A3733),
    'none': Color(0xFF3A3733),
    'minimal': Color(0xFF4A3A2C),
    'low': Color(0xFF1A3A54),
    'medium': Color(0xFF4A3A12),
    'high': Color(0xFF5A2E12),
    'xhigh': Color(0xFF5C1922),
    'max': Color(0xFF3F1D6B),
  };

  static const Map<String, Color> _reasoningLevelColors = <String, Color>{
    'off': Color(0xFFB8AFA4),
    'none': Color(0xFFB8AFA4),
    'minimal': Color(0xFFD8B98A),
    'low': Color(0xFF38BDF8),
    'medium': Color(0xFFFFCA28),
    'high': Color(0xFFFF8A3D),
    'xhigh': Color(0xFFFF6B6B),
    'max': Color(0xFFC084FC),
  };

  static Color _fillFor(String id) =>
      _reasoningFills[id.trim().toLowerCase()] ??
      _reasoningFills['medium']!;

  static Color _colorFor(String id) =>
      _reasoningLevelColors[id.trim().toLowerCase()] ??
      _reasoningLevelColors['medium']!;

  // L66-composer: поиск больше не синий — тёплый графит/медь в стиле
  // приложения и капсулы размышлений (тёмная заливка + тёплый текст).
  // Включён: тёмно-медная заливка, светло-медный текст; настроен, но
  // выключен в чате: медный акцент палитры на прозрачной заливке.
  static const Color _searchFillOn = Color(0xFF4A3220);
  static const Color _searchTextOn = Color(0xFFF2C894);

  TextEditingController get _effectiveController =>
      widget.controller ?? (_internalController ??= TextEditingController());



  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _focus.dispose();
    _internalController?.dispose();
    super.dispose();
  }

  /// Короткое уведомление «у модели нет reasoning» (H3): показывается
  /// по тапу на неактивную капсулу и по тапу на капсулу без уровней.
  void _showNoReasoningNotice() {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('У этой модели нет уровней мышления'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  /// Тап по капсуле: циклическая смена уровня размышлений ТОЛЬКО по
  /// уровням, которые перечислил каталог активной модели
  /// ([ActiveModelCapabilities.reasoningLevels]), в исходном порядке
  /// каталога. Дошли до конца списка — возвращаемся к первому элементу.
  ///
  /// H3-reasoning-catalog: делегирование во внешний бинарный колбэк
  /// (onCycleReasoning) убрано — он циклил по 2 состояниям (0/1),
  /// усекая каталог. Выбор сохраняется в настройках КАК ЕСТЬ (значение
  /// каталога, 'none' не превращается в 'off') и применяется к следующим
  /// запросам.
  void _cycleLevel() {
    HapticFeedback.lightImpact();
    final allowed = widget.capabilities.reasoningLevels;
    if (allowed.isEmpty) {
      _showNoReasoningNotice();
      return;
    }
    final current = settings.reasoningLevel.trim().toLowerCase();
    var idx = -1;
    for (var i = 0; i < allowed.length; i++) {
      if (allowed[i].trim().toLowerCase() == current) {
        idx = i;
        break;
      }
    }
    final nextRaw = allowed[(idx + 1) % allowed.length];
    settings.setReasoningLevel(nextRaw);
  }

  /// Эффективный уровень для показа в капсуле: сохранённый в настройках,
  /// если он разрешён модели; иначе первый разрешённый. Если модель
  /// требует размышления (mandatory: true, в списке нет 'none'/'off'),
  /// 'None' показан не будет — выключить размышления нельзя.
  String _effectiveReasoningId(List<String> allowed) {
    final current = settings.reasoningLevel.trim().toLowerCase();
    for (final l in allowed) {
      if (l.trim().toLowerCase() == current) return l;
    }
    return allowed.first;
  }

  /// Форматирование идентификатора уровня для текста капсулы
  /// (H3-reasoning-catalog): 'none' -> 'None' (НИКОГДА не 'Off'),
  /// 'xhigh' -> 'XHigh', 'max' -> 'Max'; неизвестные значения —
  /// с заглавной первой буквой.
  ///
  /// L65: капсула всегда конкретный уровень единого списка /
  /// каталога / learned; «По умолчанию» и «Выкл» в UI нет.
  static String formatReasoningLabel(String id) {
    switch (id.trim().toLowerCase()) {
      case 'off':
        return 'Off';
      case 'none':
        return 'None';
      case 'minimal':
        return 'Minimal';
      case 'low':
        return 'Low';
      case 'medium':
        return 'Medium';
      case 'high':
        return 'High';
      case 'xhigh':
        return 'XHigh';
      case 'max':
        return 'Max';
    }
    final t = id.trim();
    if (t.isEmpty) return 'Off';
    return '${t[0].toUpperCase()}${t.substring(1)}';
  }

  /// Долгое нажатие по капсуле: шторка со слайдером уровней размышлений.
  /// Список позиций — только уровни, которые перечислил каталог активной
  /// модели ([ActiveModelCapabilities.reasoningLevels]), в исходном
  /// порядке каталога; выбор сохраняется в настройках
  /// (settings.reasoningLevel). Если каталог уровни не перечислил —
  /// шторка с выдуманными уровнями не открывается, показывается
  /// уведомление.
  void _openReasoningSheet() {
    HapticFeedback.lightImpact();
    final levels = widget.capabilities.reasoningLevels;
    if (levels.isEmpty) {
      _showNoReasoningNotice();
      return;
    }
    showReasoningSheet(
      context,
      levels: levels,
      currentId: settings.reasoningLevel,
    );
  }

  /// Тап по капсуле «Поиск». Логика по режиму из настроек
  /// (settings.searchMode):
  ///  - off — капсула серая, поиск НЕ включается: SnackBar с подсказкой
  ///    и кнопкой «Настроить» (переход в экран настроек);
  ///  - любой другой режим — переключение локального флага текущего
  ///    чата (тёплая медная капсула <-> бледно-медная).
  void _handleToggleSearch() {
    HapticFeedback.lightImpact();
    final nativeSupported = widget.capabilities.supportsNativeSearch;
    final mode = SearchModes.fromId(settings.searchMode);
    // Модель умеет нативный поиск, а режим в настройках выключен:
    // автоматически включаем режим native — капсула сразу активна.
    if (nativeSupported && mode == SearchMode.off) {
      settings.setSearchMode(SearchMode.native.id);
    }
    if (mode == SearchMode.off && !nativeSupported) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      final controller = messenger.showSnackBar(
        SnackBar(
          content: const Text('Выберите режим поиска в настройках'),
          duration: const Duration(seconds: 3),
          action: SnackBarAction(
            label: 'Настроить',
            onPressed: _openSearchSettings,
          ),
        ),
      );
      // Страховка автоскрытия: у SnackBar с действием внутренний таймер
      // на ряде устройств не срабатывает — закрываем принудительно.
      Future<void>.delayed(const Duration(seconds: 3), () {
        try {
          controller.close();
        } catch (_) {}
      });
      return;
    }
    chatSearch.setEnabled(!chatSearch.enabled);
    if (mounted) setState(() {});
    widget.onToggleSearch?.call();
  }

  /// Переход в настройки: сразу раздел «Инструменты и MCP», где живёт
  /// секция «Поиск» (L66-settings-sections).
  void _openSearchSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const SettingsScreen(
          initialSection: SettingsSection.tools,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 160),
            alignment: Alignment.bottomCenter,
            clipBehavior: Clip.none,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(_radius),
                border: Border.all(
                  color: _focus.hasFocus
                      ? p.accent.withValues(alpha: 0.45)
                      : p.border,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 15,
                    spreadRadius: 1,
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.10),
                    blurRadius: 14,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              clipBehavior: Clip.none,
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _toolChip(p),
                  ValueListenableBuilder<ChatTool?>(
                    valueListenable: selectedChatTool,
                    builder: (context, tool, _) => TextField(
                    controller: _effectiveController,
                    focusNode: _focus,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    cursorColor: p.accent,
                    style: fontStyle(
                      settings.bodyFont,
                      size: 16,
                      color: p.text,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: false,
                      hintText: tool?.placeholder ?? 'Сообщение',
                      hintStyle: TextStyle(color: p.muted),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.fromLTRB(16, 2, 16, 11.6),
                    ),
                    minLines: 1,
                    maxLines: 6,
                  ),
                  ),
                  const SizedBox(height: 13.3),
                  // L62: ряд целиком внутри поля при любом тексте
                  // кнопки размышлений (длинная подпись у Mistral
                  // выталкивала отправку за правый край — живой
                  // тест #1082).
                  //
                  // L64 (Tedd, 2026-12-30): правая группа (скрепка +
                  // отправка) закреплена у правого края. Раньше
                  // капсулы были Flexible(loose): при короткой
                  // подписи (High/Low) остаток ширины уходил в
                  // конец ряда, скрепка с отправкой смещались влево,
                  // справа оставалось пустое место. Теперь ширина
                  // капсулы размышлений фиксирована по самой длинной
                  // подписи ЭТОЙ модели (переключение уровня соседей
                  // не двигает), ширина поиска — по его подписи, а
                  // свободное место забирает Spacer МЕЖДУ группами.
                  // На узком экране обе капсулы ужимаются
                  // поровну (ellipsis), отправка внутри поля.
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final widths =
                          _capsuleWidths(context, constraints.maxWidth);
                      final reasoningCapsule = SizedBox(
                        key: const ValueKey(
                            'composer_reasoning_capsule'),
                        width: widths.$1,
                        child: _reasoningCapsule(),
                      );
                      final searchCapsule = SizedBox(
                        key: const ValueKey('composer_search_capsule'),
                        width: widths.$2,
                        child: _searchCapsule(p),
                      );
                      final rightGroup = <Widget>[
                        if (widget.config.supportsAttachments) ...[
                          _attachButton(p),
                          const SizedBox(width: 4),
                        ],
                        _sendButton(p),
                      ];
                      if (widths.$3) {
                        // Узкий экран (320px) или длинная подпись
                        // «Встроенный поиск»: капсулы целиком в
                        // первом ряду, скрепка и отправка — вторым
                        // рядом справа внутри поля. Ничего не
                        // обрезается в «По…».
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                _toolsButton(p),
                                const SizedBox(width: 4),
                                reasoningCapsule,
                                const SizedBox(width: 6),
                                searchCapsule,
                                const Spacer(),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                const Spacer(),
                                ...rightGroup,
                              ],
                            ),
                          ],
                        );
                      }
                      // Spacer МЕЖДУ капсулами: поиск, скрепка и
                      // отправка закреплены у правого края, смена
                      // уровня соседей не двигает.
                      return Row(
                        children: [
                          _toolsButton(p),
                          const SizedBox(width: 4),
                          reasoningCapsule,
                          const Spacer(),
                          searchCapsule,
                          const SizedBox(width: 6),
                          ...rightGroup,
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Плюсик инструментов-скриптов (L21): шторка со списком.
  Widget _toolsButton(Palette p) {
    return IconButton(
      key: const ValueKey('chat_tools_plus'),
      tooltip: 'Инструменты',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        // Вечер 2026-12-31 (Tedd): плюс нейтральный — белый на
        // тёмной, графит на светлой, без тёплого оттенка p.text.
        backgroundColor: p.neutralStrong.withValues(alpha: 0.08),
        foregroundColor: p.neutralStrong,
        shape: const CircleBorder(),
      ),
      visualDensity: VisualDensity.compact,
      iconSize: 24,
      icon: const Icon(Icons.add_rounded, size: 24),
      onPressed: widget.streaming ? null : _showToolsSheet,
    );
  }

  /// Чип выбранного инструмента над полем ввода, крестик отменяет.
  /// Источники исследования переключателями не выбираются (L26,
  /// решение Tedd 2026-12-24): какие открытые базы нужны теме,
  /// решает сама модель роутер-вызовом перед сбором.
  ///
  /// L60: у «Создания документа» рядом доп. параметры чипами, как
  /// медиа-пресеты: тип содержимого и длина. Тап по чипу открывает
  /// варианты только этого параметра, выбор запоминается в
  /// настройках и сворачивает варианты. Тип отделён от формата
  /// сохранения (формат потом в Canvas), длина — словами.
  Widget _toolChip(Palette p) {
    return ValueListenableBuilder<ChatTool?>(
      valueListenable: selectedChatTool,
      builder: (context, tool, _) {
        if (tool == null) return const SizedBox.shrink();
        final isDocument = tool.id == 'create_document';
        final docType =
            DocumentContentType.fromId(settings.documentContentType) ??
                DocumentContentType.document;
        final docLength =
            DocumentLength.fromId(settings.documentLength);
        // L62 (Tedd, живой тест #1082): варианты параметра НЕ
        // вываливаются чипами в поле ввода и не раздувают его.
        // Закрытые чипы короткие и в одном ряду («Тип: PPTX»,
        // «Длина: Обычно»), тап открывает отдельное тёмное
        // окошко с перечнем столбцом, выбор закрывает окошко.
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                InputChip(
                  key: const ValueKey('chat_tool_chip'),
                  avatar: Icon(tool.icon, size: 16, color: p.accent),
                  label: Text(tool.title),
                  onDeleted: () {
                    selectedChatTool.value = null;
                  },
                  deleteIcon: const Icon(Icons.close_rounded, size: 16),
                ),
                if (isDocument) ...[
                  const SizedBox(height: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _documentParamChip(
                          p,
                          key: const ValueKey('document_type_chip'),
                          icon: Icons.dashboard_rounded,
                          label:
                              'Тип: ${documentTypeShortLabel(docType)}',
                          selected: false,
                          onTap: () => _showDocumentTypeSheet(p, docType),
                        ),
                      const SizedBox(width: 6),
                      _documentParamChip(
                          p,
                          key: const ValueKey('document_length_chip'),
                          icon: Icons.straighten_rounded,
                          label: 'Длина: ${docLength.label}',
                          selected: false,
                          onTap: () =>
                              _showDocumentLengthSheet(p, docLength),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// L62: тёмное окошко выбора параметра документа: перечень
  /// столбцом с подробностями, выбор закрывает окошко.
  Future<void> _showDocumentParamSheet(
    Palette p, {
    required String title,
    required List<({Key key, IconData icon, String label, String detail, bool selected, VoidCallback onPick})>
        options,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      // L62 heal: без isScrollControlled шторка ограничена
      // половиной экрана и перечень типа переполнял её на 15px
      // (сборка #1083). Окошко прокручивается и не выше 85%.
      isScrollControlled: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        final bottomInset = MediaQuery.viewPaddingOf(sheetContext).bottom;
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 12 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: p.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              for (final option in options)
                InkWell(
                  key: option.key,
                  borderRadius: BorderRadius.circular(14),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    option.onPick();
                    Navigator.of(sheetContext).pop();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: option.selected
                          ? p.accent.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          option.icon,
                          size: 20,
                          color: option.selected ? p.accent : p.muted,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                option.label,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 15,
                                  fontWeight: option.selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              Text(
                                option.detail,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (option.selected)
                          Icon(
                            Icons.check_rounded,
                            size: 19,
                            color: p.accent,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          ),
        );
      },
    );
  }

  void _showDocumentTypeSheet(Palette p, DocumentContentType current) {
    _showDocumentParamSheet(
      p,
      title: 'Тип документа',
      options: [
        for (final t in DocumentContentType.values)
          (
            key: ValueKey('document_type_option_${t.id}'),
            icon: switch (t) {
              DocumentContentType.document =>
                Icons.description_rounded,
              DocumentContentType.html => Icons.language_rounded,
              DocumentContentType.presentation =>
                Icons.slideshow_rounded,
              DocumentContentType.table => Icons.table_chart_rounded,
              DocumentContentType.code => Icons.code_rounded,
            },
            label: t.label,
            // L63: один главный формат без слэшей; у кода —
            // «Файл кода», а не «Файл: файл кода».
            detail: t == DocumentContentType.code
                ? 'Файл кода'
                : 'Файл: ${documentTypeResultLabel(t)}',
            selected: current == t,
            onPick: () => settings.setDocumentContentType(t.id),
          ),
      ],
    );
  }

  void _showDocumentLengthSheet(Palette p, DocumentLength current) {
    _showDocumentParamSheet(
      p,
      title: 'Длина документа',
      options: [
        for (final l in DocumentLength.values)
          (
            key: ValueKey('document_length_option_${l.id}'),
            icon: Icons.straighten_rounded,
            label: l.label,
            detail: switch (l) {
              DocumentLength.brief => 'Только главное, коротко',
              DocumentLength.normal => 'Полная структура, по делу',
              DocumentLength.detailed => 'Глубокий разбор с примерами',
            },
            selected: current == l,
            onPick: () => settings.setDocumentLength(l.id),
          ),
      ],
    );
  }

  /// Компактный чип параметра документа — тот же вид, что чипы
  /// медиа/TTS-пресетов в adaptive_chat_input_bar.
  Widget _documentParamChip(
    Palette p, {
    required Key key,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final bg = selected
        ? p.accent.withValues(alpha: 0.18)
        : p.bg.withValues(alpha: 0.55);
    final fg = selected ? p.accent : p.text;
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(14),
      onTap: widget.streaming ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? p.accent : p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 17, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 12,
                fontWeight:
                    selected ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showToolsSheet() {
    // L26-tools-sheet: без заголовка «Инструменты» и описания под
    // ним (решение Tedd 2026-12-24) — сразу компактный список в
    // тёплой теме: иконка в мягком круге, название, короткое
    // описание под ним.
    final p = settings.palette;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          // Восемь инструментов на маленьком экране: шторка не выше
          // 85% экрана, список прокручивается, а не уезжает за край.
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
            ),
            child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 12),
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: p.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              for (final tool in kChatTools)
                InkWell(
                  key: ValueKey('chat_tool_${tool.id}'),
                  borderRadius: BorderRadius.circular(14),
                  // Без светлого пятна/тени на выбранном: подсветка
                  // нажатия и hover выключены, выделение — ровная
                  // заливка с рамкой ниже.
                  splashColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  hoverColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _selectTool(tool);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: selectedChatTool.value?.id == tool.id
                          ? p.accent.withValues(alpha: 0.12)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selectedChatTool.value?.id == tool.id
                            ? p.accent.withValues(alpha: 0.45)
                            : Colors.transparent,
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: p.accent.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(tool.icon, size: 19, color: p.accent),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                tool.title,
                                style: TextStyle(
                                  color: p.text,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                tool.subtitle,
                                style: TextStyle(
                                  color: p.muted,
                                  fontSize: 12.5,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (selectedChatTool.value?.id == tool.id)
                          Icon(
                            Icons.check_rounded,
                            size: 18,
                            color: p.accent,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
            ),
          ),
        );
      },
    );
  }

  void _selectTool(ChatTool tool) {
    // L23-tools-capsule: выбор инструмента НЕ подставляет текст в
    // поле ввода и не портит набранное — меняется только placeholder
    // и чип над полем. Выжимка по ссылке честно гасит капсулу
    // поиска: в её запросе только чтение страницы.
    selectedChatTool.value = tool;
    if (tool.needsSearch) chatSearch.setEnabled(true);
    if (tool.suppressSearch) chatSearch.setEnabled(false);
    _focus.requestFocus();
  }


  /// L64: ширины капсул размышлений и поиска для ряда ввода.
  ///
  /// Капсула размышлений — по самой длинной подписи среди уровней
  /// ЭТОЙ модели (единый список: Minimal/Medium; нет уровней:
  /// «Мышление»), поэтому все уровни одной модели имеют одну
  /// ширину и переключение не двигает поиск, скрепку и отправку.
  /// Капсула поиска — по её подписи (вкл/выкл подпись не меняет).
  /// Если обе не влезают рядом с плюсом, скрепкой и отправкой,
  /// ужимаются поровну: текст уходит в ellipsis, ряд
  /// целиком остаётся внутри поля (фикс L62 не ломается).
  /// (ширина размышлений, ширина поиска, нужен ли второй ряд).
  /// Капсулы крупные, как на старом скриншоте Tedd: высота 44,
  /// шрифт 14. Обе подписи целиком: если в один ряд рядом с
  /// плюсом, скрепкой и отправкой не влезают — второй ряд, а не
  /// ellipsis («По…» был дефектом #1116).
  (double, double, bool) _capsuleWidths(
      BuildContext context, double maxWidth) {
    double textWidth(String label) {
      final base = DefaultTextStyle.of(context).style;
      final painter = TextPainter(
        text: TextSpan(
          text: label,
          style: base.copyWith(
            fontSize: 14,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      return painter.width;
    }

    final List<String> reasoningLabels;
    if (widget.capabilities.reasoningLevels.isEmpty) {
      reasoningLabels = const <String>['Мышление'];
    } else {
      reasoningLabels = <String>[
        for (final id in widget.capabilities.reasoningLevels)
          formatReasoningLabel(id),
      ];
    }
    // Иконка 20 + зазор 5 + padding 10*2 + обводка 2 + запас 3.
    const chrome = 20.0 + 5 + 20 + 2 + 3;
    var reasoning = chrome;
    for (final label in reasoningLabels) {
      final w = textWidth(label) + chrome;
      if (w > reasoning) reasoning = w;
    }
    final searchLabel =
        widget.capabilities.supportsNativeSearch ? 'Встроенный поиск' : 'Поиск';
    final search = textWidth(searchLabel) + chrome;

    // Плюс 30 + 4, зазор перед скрепкой 6, скрепка 30 + 4,
    // отправка 48, минимальный Spacer 6.
    final fixed = 30 + 4 + 6 + 48 + 6 +
        (widget.config.supportsAttachments ? 30 + 4 : 0);
    final available = maxWidth - fixed;
    final twoRows = reasoning + search > available;
    if (twoRows) {
      // В двух рядах капсулам доступна ширина без скрепки/отправки:
      // плюс 30 + 4 + зазор 6. Если и туда не влезают (экран уже
      // 320 или крупный системный шрифт) — ужимаются поровну, текст
      // масштабируется FittedBox-ом целиком, без ellipsis.
      final rowAvailable = maxWidth - 30 - 4 - 6;
      final total = reasoning + search;
      if (total > rowAvailable && total > 0) {
        final scale = rowAvailable / total;
        return (reasoning * scale, search * scale, true);
      }
    }
    return (reasoning, search, twoRows);
  }

  Widget _attachButton(Palette p) {
    return IconButton(
      key: const ValueKey('composer_attach'),
      tooltip: 'Прикрепить файл',
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        // Вечер 2026-12-31 (Tedd): скрепка нейтральная серая/
        // металлическая, как на старом скриншоте, без жёлтого и
        // медного оттенка и без тёплого круга подложки.
        backgroundColor: Colors.transparent,
        foregroundColor: p.neutralIcon,
        shape: const CircleBorder(),
      ),
      visualDensity: VisualDensity.compact,
      iconSize: 24,
      icon: const Icon(Icons.attach_file, size: 24),
      onPressed: widget.streaming ? null : widget.onAttach,
    );
  }


  Widget _sendButton(Palette p) {
    // Отправка недоступна, пока хоть одно вложение обрабатывается.
    final canSend = widget.onSend != null && !widget.attachmentsBusy;
    return IconButton.filled(
      tooltip: widget.streaming ? 'Остановить' : 'Отправить',
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      onPressed: widget.streaming
          ? widget.onStop
          : (canSend ? widget.onSend : null),
      style: IconButton.styleFrom(
        backgroundColor: p.accent,
        // Тёмный графит на меди: белый даёт слабый контраст
        // (как у медной кнопки «Новый чат» в меню).
        foregroundColor: const Color(0xFF25180F),
        disabledBackgroundColor: p.accent.withValues(alpha: 0.35),
        shape: const CircleBorder(),
      ),
      icon: Icon(
        // L68 (Tedd): отправка — бумажный самолётик вместо
        // стрелки вверх, в медном круге.
        widget.streaming ? Icons.stop_rounded : Icons.send_rounded,
        size: 23,
      ),
    );
  }

  Widget _buildReasoningIcon(
      ReasoningLevel level, Color levelColor, String effectiveId) {
    // L17-typography: иконка одним тёплым цветом уровня, без
    // красно-жёлтого градиента; none/minimal — свои иконки, а не
    // «выключено» из fromId.
    final id = effectiveId.trim().toLowerCase();
    final icon = switch (id) {
      'none' || 'off' => Icons.power_settings_new,
      'minimal' => Icons.eco_outlined,
      'low' => Icons.bolt,
      'medium' => Icons.balance,
      'high' => Icons.local_fire_department_rounded,
      'xhigh' => Icons.whatshot,
      'max' => Icons.all_inclusive,
      _ => level.icon,
    };
    return SizedBox(
      width: 20,
      height: 20,
      child: Center(child: Icon(icon, size: 20, color: levelColor)),
    );
  }

  /// Неактивная капсула «Мышление» (H3-reasoning-catalog): каталог не
  /// перечислил уровни (модель без reasoning либо reasoning без списка).
  /// Капсула ОСТАЁТСЯ видимой в состоянии DISABLED: тап показывает
  /// короткое уведомление, шторка не открывается, уровень не меняется.
  Widget _unavailableReasoningCapsule() {
    final p = settings.palette;
    return Tooltip(
      message: 'У этой модели нет уровней мышления',
      child: InkWell(
        borderRadius: BorderRadius.circular(_radius),
        onTap: widget.streaming
            ? null
            : _showNoReasoningNotice,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          height: 44,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF3A3733).withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(_radius),
            border: Border.all(color: p.border),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                Icons.psychology_outlined,
                size: 20,
                color: Colors.grey,
              ),
              SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                'Мышление',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: Colors.grey,
                ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _reasoningCapsule() {
    final allowed = widget.capabilities.reasoningLevels;
    if (allowed.isEmpty) {
      // H3-reasoning-catalog: каталог не перечислил уровни размышлений —
      // капсула остаётся видимой в состоянии DISABLED (tap показывает
      // уведомление), никаких выдуманных уровней не подставляется.
      return _unavailableReasoningCapsule();
    }
    final effectiveId = _effectiveReasoningId(allowed);
    final label = formatReasoningLabel(effectiveId);
    final level = ReasoningMapper.fromId(effectiveId);
    final fill = _fillFor(effectiveId);
    final levelColor = _colorFor(effectiveId);
    final Widget leading =
        _buildReasoningIcon(level, levelColor, effectiveId);
    return Tooltip(
      message:
          'Уровень размышлений: $label (тап — сменить, удержание — подробно)',
      child: InkWell(
        borderRadius: BorderRadius.circular(_radius),
        onTap: widget.streaming ? null : _cycleLevel,
        onLongPress: widget.streaming ? null : _openReasoningSheet,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          height: 44,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(_radius),
            border: Border.all(color: levelColor.withValues(alpha: 0.35)),
            boxShadow: [
              BoxShadow(
                color: fill.withValues(alpha: 0.35),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              leading,
              const SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  color: levelColor,
                ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchCapsule(Palette p) {
    final nativeSupported = widget.capabilities.supportsNativeSearch;
    final configuredMode = SearchModes.fromId(settings.searchMode);
    // Модель с нативным поиском: капсула активна, даже если в настройках
    // режим не выбран — при тапе режим native включается автоматически.
    final available = configuredMode != SearchMode.off || nativeSupported;
    final on = available && chatSearch.enabled;
    final Color fill;
    final Color content;
    final Color borderColor;
    if (!available) {
      // Состояние 1: SearchMode.off — приглушённая неактивная капсула.
      fill = const Color(0xFF3A3733).withValues(alpha: 0.25);
      content = p.muted;
      borderColor = p.border;
    } else if (configuredMode == SearchMode.native ||
        (nativeSupported && on)) {
      // Состояние 2: режим native либо поиск включён в чате — тёплая
      // медная активная капсула (L66: не синяя).
      fill = _searchFillOn;
      content = _searchTextOn;
      borderColor = _searchTextOn.withValues(alpha: 0.35);
    } else {
      // Состояние 3: режим настроен, но временно отключён для чата —
      // медный акцент палитры.
      fill = p.accent.withValues(alpha: 0.14);
      content = p.accent;
      borderColor = p.accent.withValues(alpha: 0.45);
    }
    return InkWell(
      borderRadius: BorderRadius.circular(_radius),
      onTap: widget.streaming ? null : _handleToggleSearch,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(_radius),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/icons/search.svg',
              width: 20,
              height: 20,
              colorFilter: ColorFilter.mode(content, BlendMode.srcIn),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  nativeSupported ? 'Встроенный поиск' : 'Поиск',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: content,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
