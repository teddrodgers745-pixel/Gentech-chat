// Copyright (c) 2026 Minkail. All rights reserved.

// L39-export-menu-format-row (Tedd, 2026-12-25): меню экспорта —
// компактное выпадающее сверху справа, по форме как старое
// popup-меню Canvas на скрине Tedd: тёмное меню под иконкой
// справа сверху с теми же отступами, шрифтом и скруглением,
// не лист снизу.
// Всё вертикально, никаких чипов и горизонтальных рядов: сверху
// подпись «Формат», под ней название текущего формата с
// шевроном; нажатие на название открывает выбор формата
// вертикальным списком названий с галочкой у текущего, выбор
// возвращает в основное меню с обновлённым названием, чтобы
// сразу нажать «Поделиться» или «Сохранить» уже в выбранном
// формате. В просмотрщике файла ещё «Открыть в Canvas». Одно
// меню на Canvas и просмотрщик, чтобы форма и порядок действий
// не расходились между экранами.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_state.dart';

/// Показывает выпадающее меню экспорта под иконкой
/// [anchorKey] в правом верхнем углу. Возвращает 'share', 'save',
/// 'canvas' или null при закрытии тапом снаружи. Выбор формата
/// сразу уходит в [onFormatChanged] (экран запоминает формат и
/// пересобирает превью), меню при этом не закрывается: человек
/// выбирает формат в списке и возвращается в основное меню, где
/// тут же жмёт действие под строкой формата.
Future<String?> showExportDropdownMenu(
  BuildContext context, {
  required GlobalKey anchorKey,
  required List<String> formats,
  required String selectedFormat,
  required String Function(String format) labelFor,
  required ValueChanged<String> onFormatChanged,
  required String keyPrefix,
  bool includeOpenCanvas = false,
  // L41 (Tedd): в Canvas меню ещё уже и вертикальнее (224dp),
  // в просмотрщике форма «отлично» и не меняется (252dp).
  double menuWidth = 252,
  String? shareKey,
  String? saveKey,
}) {
  final p = settings.palette;
  final anchorContext = anchorKey.currentContext;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  var top = kToolbarHeight + 4;
  var right = 8.0;
  if (anchorContext != null && overlay != null) {
    final box = anchorContext.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final rect =
          box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
      top = rect.bottom + 2;
      // L40 (Tedd): меню вплотную к правой стенке, минимальный
      // отступ, а не как раньше чуть отходя от края.
      right = (overlay.size.width - rect.right).clamp(4.0, 8.0);
    }
  }
  var selected = selectedFormat;
  var pickingFormat = false;
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Закрыть меню экспорта',
    barrierColor: Colors.black.withValues(alpha: 0.10),
    transitionDuration: const Duration(milliseconds: 120),
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(animation),
          alignment: Alignment.topRight,
          child: child,
        ),
      );
    },
    pageBuilder: (ctx, animation, secondaryAnimation) {
      final screen = MediaQuery.sizeOf(ctx);
      // Как старое popup-меню со скрина Tedd, но уже и вплотную
      // к правой стенке (L40): около 252dp за счёт левого края,
      // меню выглядит более вертикально; название формата
      // целиком, без обрезки («Markdown» влезает).
      final width = math.min(menuWidth, screen.width - right - 8);
      return Stack(
        children: [
          Positioned(
            top: top,
            right: right,
            width: width,
            child: Material(
              key: ValueKey('${keyPrefix}_menu'),
              color: p.surface,
              elevation: 10,
              shadowColor: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(8),
              clipBehavior: Clip.antiAlias,
              child: StatefulBuilder(
                builder: (ctx, setMenuState) {
                  // Строка старого меню: подпись от левого края,
                  // без иконки, как прежнее popup-меню.
                  Widget action({
                    required String key,
                    required String label,
                    required String value,
                  }) {
                    return InkWell(
                      key: ValueKey(key),
                      onTap: () => Navigator.of(ctx).pop(value),
                      child: SizedBox(
                        height: 48,
                        child: Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              label,
                              maxLines: 1,
                              style: TextStyle(
                                  fontSize: 15, color: p.text),
                            ),
                          ),
                        ),
                      ),
                    );
                  }

                  // Основное меню: «Формат» подписью, под ней
                  // название текущего формата с шевроном — весь
                  // блок нажимаемый и открывает выбор. Ниже
                  // разделитель и действия вертикально.
                  List<Widget> mainMenu() => [
                        InkWell(
                          key: ValueKey('${keyPrefix}_format_row'),
                          onTap: () =>
                              setMenuState(() => pickingFormat = true),
                          child: Padding(
                            padding:
                                const EdgeInsets.fromLTRB(16, 12, 12, 12),
                            child: Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  'Формат',
                                  style: TextStyle(
                                      fontSize: 12.5, color: p.muted),
                                ),
                                const SizedBox(height: 2),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        labelFor(selected),
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                          color: p.text,
                                        ),
                                      ),
                                    ),
                                    Icon(Icons.chevron_right_rounded,
                                        size: 20, color: p.muted),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        Divider(
                            height: 1, thickness: 1, color: p.divider),
                        action(
                          key: shareKey ?? '${keyPrefix}_share',
                          label: 'Поделиться',
                          value: 'share',
                        ),
                        action(
                          key: saveKey ?? '${keyPrefix}_save',
                          label: 'Сохранить',
                          value: 'save',
                        ),
                        if (includeOpenCanvas)
                          action(
                            key: '${keyPrefix}_open_canvas',
                            label: 'Открыть в Canvas',
                            value: 'canvas',
                          ),
                        const SizedBox(height: 4),
                      ];

                  // Выбор формата: вертикальный список названий
                  // с галочкой у текущего. Первая строка —
                  // назад в основное меню без смены формата.
                  // Выбор названия тоже возвращает в основное
                  // меню, уже с новым форматом в строке.
                  List<Widget> formatPicker() => [
                        InkWell(
                          key: ValueKey('${keyPrefix}_format_back'),
                          onTap: () =>
                              setMenuState(() => pickingFormat = false),
                          child: SizedBox(
                            height: 48,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12),
                              child: Row(
                                children: [
                                  Icon(Icons.chevron_left_rounded,
                                      size: 20, color: p.muted),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Формат',
                                    style: TextStyle(
                                        fontSize: 15, color: p.text),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Divider(
                            height: 1, thickness: 1, color: p.divider),
                        for (final format in formats)
                          Semantics(
                            button: true,
                            selected: format == selected,
                            label: labelFor(format),
                            child: InkWell(
                              key: ValueKey(
                                  '${keyPrefix}_format_$format'),
                              onTap: () {
                                setMenuState(() {
                                  selected = format;
                                  pickingFormat = false;
                                });
                                onFormatChanged(format);
                              },
                              child: SizedBox(
                                height: 48,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 18,
                                        child: format == selected
                                            ? Icon(Icons.check_rounded,
                                                size: 18, color: p.accent)
                                            : null,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          labelFor(format),
                                          maxLines: 1,
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight:
                                                format == selected
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                            color: format == selected
                                                ? p.accent
                                                : p.text,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 4),
                      ];

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children:
                        pickingFormat ? formatPicker() : mainMenu(),
                  );
                },
              ),
            ),
          ),
        ],
      );
    },
  );
}
