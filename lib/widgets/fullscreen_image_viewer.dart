// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

/// Полноэкранный просмотр изображения (J5-image-viewer): чёрный фон,
/// картинка по центру с fit contain, pinch-zoom через InteractiveViewer
/// и ДВОЙНОЙ ТАП — плавный зум до ~2x с центром в точке тапа; повторный
/// двойной тап возвращает к исходному масштабу (fit).
///
/// Один виджет используется и в чате (message_view.dart
/// `_openFullscreenImage`), и в галерее (artifacts_gallery_screen.dart
/// `_openViewer`) — двойной тап работает одинаково
/// (J5-T-DOUBLE-TAP, J5-T-PINCH, J5-T-GALLERY-VIEWER).
///
/// Ключи `fullscreen_image_viewer` и `fullscreen_image_double_tap` —
/// точки проверки в живых тестах (масштаб читается из
/// transformationController контроллера InteractiveViewer).
class FullscreenImageViewer extends StatefulWidget {
  /// Заголовок AppBar (в галерее — имя файла; в чате не задаётся).
  final String? title;

  /// Содержимое просмотра: картинка с fit contain.
  final Widget child;

  /// Дополнительные кнопки AppBar (например, «Скачать»).
  final List<Widget>? actions;

  const FullscreenImageViewer({
    super.key,
    this.title,
    required this.child,
    this.actions,
  });

  @override
  State<FullscreenImageViewer> createState() => _FullscreenImageViewerState();
}

class _FullscreenImageViewerState extends State<FullscreenImageViewer>
    with SingleTickerProviderStateMixin {
  /// Масштаб двойного тапа (J5-T-DOUBLE-TAP: зум in ~2x).
  static const double _zoomInScale = 2.0;

  /// Порог «исходного» масштаба для переключения in/out: после pinch
  /// зума 1.0 практически не встречается, поэтому сравниваем с 1.2.
  static const double _fitScaleThreshold = 1.2;

  final TransformationController _transform = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _matrixAnim;

  @override
  void initState() {
    super.initState();
    _anim.addListener(_applyAnimation);
  }

  void _applyAnimation() {
    final Animation<Matrix4>? animation = _matrixAnim;
    if (animation != null) _transform.value = animation.value;
  }

  @override
  void dispose() {
    _anim.dispose();
    _transform.dispose();
    super.dispose();
  }

  /// Двойной тап: из исходного состояния — плавный зум к ~2x с центром
  /// в точке тапа; из увеличенного — плавный возврат к fit (масштаб 1).
  void _handleDoubleTapDown(TapDownDetails details) {
    final Offset position = details.localPosition;
    final Matrix4 current = _transform.value;
    final double currentScale = current.getMaxScaleOnAxis();
    final bool zoomIn = currentScale <= _fitScaleThreshold;

    final Matrix4 target;
    if (zoomIn) {
      // При масштабе 1 точка под пальцем совпадает с дочерней точкой:
      // s * p + t = p  =>  t = (1 - s) * p.
      target = Matrix4.identity()
        ..translateByDouble(
          position.dx * (1 - _zoomInScale),
          position.dy * (1 - _zoomInScale),
          0,
          1,
        )
        ..scaleByDouble(_zoomInScale, _zoomInScale, 1, 1);
    } else {
      target = Matrix4.identity();
    }

    _matrixAnim = Matrix4Tween(begin: current, end: target).animate(
      CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic),
    );
    _anim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: (widget.title != null && widget.title!.trim().isNotEmpty)
            ? Text(
                widget.title!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            : null,
        actions: widget.actions,
      ),
      body: Center(
        child: GestureDetector(
          key: const ValueKey('fullscreen_image_double_tap'),
          onDoubleTapDown: _handleDoubleTapDown,
          onDoubleTap: () {},
          child: InteractiveViewer(
            key: const ValueKey('fullscreen_image_viewer'),
            transformationController: _transform,
            minScale: 0.5,
            maxScale: 5.0,
            panEnabled: true,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
