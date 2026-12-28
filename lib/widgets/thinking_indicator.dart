// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart';

/// Анимированная плашка «Думает... Nс» для reasoning-моделей:
/// три мягко пульсирующие точки в акценте темы (без мозга,
/// решение Tedd 2026-12-23).
///
/// Показывается, пока идёт стриминг, а текст ответа ещё не пришёл
/// (модели o1/o3/gemini-thinking думают 10-20 секунд до первого токена).
/// Таймер счётчика секунд запускается при появлении виджета в дереве
/// (старт стрима с пустым content) и отменяется в dispose, когда пришёл
/// первый токен и плашка скрылась.
class ThinkingIndicator extends StatefulWidget {
  final Palette p;

  /// Подпись плашки; по умолчанию «Думает...». L59: генерация
  /// документа показывает ту же плашку с подписью про документ.
  final String label;

  const ThinkingIndicator({
    super.key,
    required this.p,
    this.label = 'Думает...',
  });

  @override
  State<ThinkingIndicator> createState() => _ThinkingIndicatorState();
}

class _ThinkingIndicatorState extends State<ThinkingIndicator> {
  Timer? _timer;
  int _seconds = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds += 1);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: p.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ThinkingDots(color: p.accent),
            const SizedBox(width: 10),
            Text(
              '${widget.label} ${_seconds}с',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Три мягко пульсирующие точки в акценте темы, волна слева направо.
class _ThinkingDots extends StatefulWidget {
  final Color color;

  const _ThinkingDots({required this.color});

  @override
  State<_ThinkingDots> createState() => _ThinkingDotsState();
}

class _ThinkingDotsState extends State<_ThinkingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        return Row(
          key: const ValueKey('thinking_dots'),
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              _dot(i),
            ],
          ],
        );
      },
    );
  }

  Widget _dot(int i) {
    // Фаза каждой точки сдвинута, волна идёт слева направо.
    final phase = (_c.value - i * 0.18) % 1.0;
    final t = Curves.easeInOut.transform(
      phase < 0.5 ? phase * 2 : (1 - phase) * 2,
    );
    return Opacity(
      opacity: 0.35 + 0.65 * t,
      child: Transform.scale(
        scale: 0.8 + 0.35 * t,
        child: Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}
