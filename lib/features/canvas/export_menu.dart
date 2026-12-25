// Copyright (c) 2026 Minkail. All rights reserved.

// L37-export-menu-compact (Tedd, 2026-12-25): меню экспорта —
// компактное выпадающее сверху справа, по форме как старое
// popup-меню Canvas на скрине Tedd: узкий тёмный прямоугольник
// около 260dp под иконкой, а не карточка во всю ширину. Внутри
// сверху компактный ряд чипов форматов в одну строку
// (конвертация), разделитель и плотные строки «Поделиться»,
// «Сохранить» без названий форматов; в просмотрщике файла ещё
// «Открыть в Canvas». Одно меню на Canvas и просмотрщик, чтобы
// форма и порядок действий не расходились между экранами.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_state.dart';

/// Показывает компактное выпадающее меню экспорта под иконкой
/// [anchorKey] в правом верхнем углу. Возвращает 'share', 'save',
/// 'canvas' или null при закрытии тапом снаружи. Выбор чипа сразу
/// уходит в [onFormatChanged] (экран запоминает формат и
/// пересобирает превью), меню при этом не закрывается: человек
/// выбирает формат и тут же жмёт действие под ним.
Future<String?> showExportDropdownMenu(
  BuildContext context, {
  required GlobalKey anchorKey,
  required List<String> formats,
  required String selectedFormat,
  required String Function(String format) labelFor,
  required ValueChanged<String> onFormatChanged,
  required String keyPrefix,
  bool includeOpenCanvas = false,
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
      final rect = box.localToGlobal(Offset.zero, ancestor: overlay) &
          box.size;
      top = rect.bottom + 2;
      right = (overlay.size.width - rect.right).clamp(8.0, 64.0);
    }
  }
  var selected = selectedFormat;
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
      // Как старое popup-меню: около 260dp, прижато справа под
      // иконкой, на узком экране не шире экрана с полями.
      final width = math.min(260.0, screen.width - right - 8);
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
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: StatefulBuilder(
                builder: (ctx, setMenuState) {
                  Widget chip(String format) {
                    final isSelected = format == selected;
                    return Expanded(
                      child: Semantics(
                        button: true,
                        selected: isSelected,
                        label: labelFor(format),
                        child: InkWell(
                          key: ValueKey('${keyPrefix}_format_$format'),
                          borderRadius: BorderRadius.circular(15),
                          onTap: () {
                            setMenuState(() => selected = format);
                            onFormatChanged(format);
                          },
                          child: Container(
                            height: 30,
                            alignment: Alignment.center,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 4),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? p.accent.withValues(alpha: 0.18)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(15),
                              border: Border.all(
                                color:
                                    isSelected ? p.accent : p.divider,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isSelected) ...[
                                  Icon(Icons.check_rounded,
                                      size: 13, color: p.accent),
                                  const SizedBox(width: 2),
                                ],
                                Flexible(
                                  child: Text(
                                    labelFor(format),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: isSelected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color:
                                          isSelected ? p.accent : p.muted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }

                  Widget action({
                    required String key,
                    required IconData icon,
                    required String label,
                    required String value,
                  }) {
                    return InkWell(
                      key: ValueKey(key),
                      onTap: () => Navigator.of(ctx).pop(value),
                      child: SizedBox(
                        height: 44,
                        child: Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(
                            children: [
                              Icon(icon, size: 18, color: p.accent),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 14, color: p.text),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                        child: Row(
                          children: [
                            for (var i = 0; i < formats.length; i++) ...[
                              if (i > 0) const SizedBox(width: 6),
                              chip(formats[i]),
                            ],
                          ],
                        ),
                      ),
                      Divider(height: 1, thickness: 1, color: p.divider),
                      action(
                        key: shareKey ?? '${keyPrefix}_share',
                        icon: Icons.share_rounded,
                        label: 'Поделиться',
                        value: 'share',
                      ),
                      action(
                        key: saveKey ?? '${keyPrefix}_save',
                        icon: Icons.download_rounded,
                        label: 'Сохранить',
                        value: 'save',
                      ),
                      if (includeOpenCanvas)
                        action(
                          key: '${keyPrefix}_open_canvas',
                          icon: Icons.dashboard_rounded,
                          label: 'Открыть в Canvas',
                          value: 'canvas',
                        ),
                      const SizedBox(height: 4),
                    ],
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
