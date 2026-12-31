// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// L68: знак GenTech вместо спидометра на главной (Tedd,
/// 2026-12-31). Простая векторная «G»: медная дуга с разрывом
/// справа и горизонтальная перекладина — та же геометрия, что
/// у иконки приложения и splash (tools/android_patch.py
/// рисует её в adaptive icon / mipmap / launch drawable),
/// тёплый графит + медь палитры приложения. Без ассетов:
/// CustomPaint, размер любой.
class GenTechLogo extends StatelessWidget {
  final double size;

  /// Плитка графита под знаком (на главной и в иконке). Без
  /// плитки — только медный знак на прозрачном фоне.
  final bool tile;

  const GenTechLogo({super.key, this.size = 64, this.tile = true});

  static const Color graphite = Color(0xFF242321);
  static const Color copper = Color(0xFFD99A6C);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey<String>('gentech_logo'),
      width: size,
      height: size,
      child: CustomPaint(painter: _GenTechLogoPainter(tile: tile)),
    );
  }
}

class _GenTechLogoPainter extends CustomPainter {
  final bool tile;
  const _GenTechLogoPainter({required this.tile});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    if (tile) {
      final rrect = RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(w * 0.24),
      );
      canvas.drawRRect(
        rrect,
        Paint()..color = GenTechLogo.graphite,
      );
      canvas.drawRRect(
        rrect.deflate(0.75),
        Paint()
          ..color = GenTechLogo.copper.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    final center = Offset(w / 2, w / 2);
    final radius = w * 0.27;
    final stroke = w * 0.085;
    final paint = Paint()
      ..color = GenTechLogo.copper
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    // Дуга «G»: разрыв справа между -34° и +34°.
    const gap = 34 * math.pi / 180;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      gap,
      2 * math.pi - 2 * gap,
      false,
      paint,
    );
    // Перекладина G: от центра к правому краю дуги.
    canvas.drawLine(
      center,
      Offset(center.dx + radius * 1.04, center.dy),
      paint,
    );
  }

  @override
  bool shouldRepaint(_GenTechLogoPainter old) => old.tile != tile;
}
