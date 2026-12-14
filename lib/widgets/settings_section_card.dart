// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

import '../theme.dart';

/// L10-settings-cards: единая карточная оболочка раздела настроек.
///
/// Выделяет раздел контуром (тонкая граница из `Palette.border`),
/// оттенком (фон `Palette.card` вместо плоского фона экрана) и мягкой
/// тенью (деликатной в светлых темах, заметнее в тёмных). Тему и палитры
/// правка не меняет: все визуальные токены берутся из текущей `Palette`,
/// поэтому карточка автоматически корректна во всех четырёх темах
/// (Тёмная, Светлая, Книжная, AMOLED).
///
/// Карточка НЕ применяется к OAuth-карточкам PolzaAuthSection /
/// RouterAiAuthSection — у них уже есть собственная рамка, вкладывать
/// поверх неё вторую запрещено.
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.palette,
    required this.children,
    this.padding = const EdgeInsets.fromLTRB(16, 12, 16, 12),
  });

  /// Текущая палитра приложения (источник визуальных токенов).
  final Palette palette;

  /// Содержимое раздела без заголовка-разделителя `_section`.
  final List<Widget> children;

  /// Внутренние отступы карточки.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        // Оттенок: тонированная поверхность карточки.
        color: palette.card,
        borderRadius: BorderRadius.circular(20),
        // Контур: тонкая граница в палитре приложения.
        border: Border.all(color: palette.border, width: 1),
        // Мягкая тень.
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: palette.isDark
                ? Colors.black.withValues(alpha: 0.30)
                : Colors.black.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}
