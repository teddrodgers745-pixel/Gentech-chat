// Copyright (c) 2026 Minkail. All rights reserved.

// L36-export-menu-top (Tedd, 2026-12-25): меню экспорта —
// выпадающее сверху справа от иконки в шапке, как старое меню
// Canvas на скрине Tedd, а не лист снизу. Внутри: сверху чипы
// форматов (конвертация), под ними «Поделиться» и «Сохранить»
// без названий форматов; в просмотрщике файла добавляется
// «Открыть в Canvas». Одно меню на Canvas и просмотрщик, чтобы
// порядок действий не расходился между экранами.

import 'package:flutter/material.dart';

import '../../app_state.dart';

/// Показывает выпадающее меню экспорта под иконкой [anchorKey]
/// в правом верхнем углу. Возвращает 'share', 'save', 'canvas'
/// или null при закрытии тапом снаружи. Выбор чипа сразу уходит
/// в [onFormatChanged] (экран запоминает формат и пересобирает
/// превью), меню при этом не закрывается: человек выбирает
/// формат и тут же жмёт действие под ним.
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
      top = rect.bottom + 4;
      right = (overlay.size.width - rect.right).clamp(8.0, 64.0);
    }
  }
  var selected = selectedFormat;
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Закрыть меню экспорта',
    barrierColor: Colors.black.withValues(alpha: 0.18),
    transitionDuration: const Duration(milliseconds: 140),
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      return FadeTransition(
        opacity: animation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(animation),
          alignment: Alignment.topRight,
          child: child,
        ),
      );
    },
    pageBuilder: (ctx, animation, secondaryAnimation) {
      final screen = MediaQuery.sizeOf(ctx);
      return Stack(
        children: [
          Positioned(
            top: top,
            right: right,
            width: (screen.width - right - 16).clamp(240.0, 320.0),
            child: Material(
              key: ValueKey('${keyPrefix}_menu'),
              color: p.surface,
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: StatefulBuilder(
                builder: (ctx, setMenuState) {
                  Widget action({
                    required String key,
                    required IconData icon,
                    required String label,
                    required String value,
                  }) {
                    return ListTile(
                      key: ValueKey(key),
                      dense: true,
                      leading: Icon(icon, size: 19, color: p.accent),
                      title: Text(
                        label,
                        style: TextStyle(fontSize: 14.5, color: p.text),
                      ),
                      onTap: () => Navigator.of(ctx).pop(value),
                    );
                  }

                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final format in formats)
                              ChoiceChip(
                                key: ValueKey('${keyPrefix}_format_$format'),
                                label: Text(labelFor(format)),
                                selected: format == selected,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) {
                                  setMenuState(() => selected = format);
                                  onFormatChanged(format);
                                },
                              ),
                          ],
                        ),
                      ),
                      Divider(height: 12, color: p.divider),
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
                      const SizedBox(height: 6),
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
