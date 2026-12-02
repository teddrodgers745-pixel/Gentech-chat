// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

/// Полноэкранный просмотр изображения (J5-image-viewer): чёрный фон,
/// картинка по центру, вписанная в ВЕСЬ экран (fit contain), pinch-zoom
/// через InteractiveViewer и ДВОЙНОЙ ТАП — плавный зум до ~2x с центром
/// в точке тапа; повторный двойной тап возвращает к исходному масштабу
/// (fit).
///
/// Один виджет используется и в чате (message_view.dart
/// `_openFullscreenImage`), и в галерее (artifacts_gallery_screen.dart
/// `_openViewer`) — двойной тап работает одинаково
/// (J5-T-DOUBLE-TAP, J5-T-PINCH, J5-T-GALLERY-VIEWER).
///
/// Ключи `fullscreen_image_viewer` и `fullscreen_image_double_tap` —
/// точки проверки в живых тестах (масштаб читается из
/// transformationController контроллера InteractiveViewer).
///
/// J5-fix-tests (по логу CI run 46272757206):
/// - ребёнок InteractiveViewer обёрнут в SizedBox.expand: без обёртки
///   вьюер и зона жеста двойного тапа сжимаются до размера ребёнка —
///   пока картинка не декодирована, размер нулевой, тапы уходят мимо
///   жеста и двойной тап не срабатывает. С обёрткой зона жеста занимает
///   весь экран, а изображение (все вызывающие передают fit: contain)
///   вписывается в экран без искажения пропорций;
/// - двойной тап распознаётся по сырым событиям Listener'а, а не через
///   GestureDetector.onDoubleTap: пан/скейл-распознаватели
///   InteractiveViewer конкурируют с double-tap за одиночный тап в
///   жестовой арене, и onDoubleTap мог не срабатывать. Слушатель сырых
///   событий получает down/up всегда, независимо от исхода арены —
///   поведение детерминировано и в тестах (fake-async), и в рантайме.
///
/// U1-fix-viewer: у Listener появился onPointerCancel — при отмене
/// касания системным жестом (свайп «назад», перехват долгого нажатия,
/// переключение приложения) сессия распознавания сбрасывается целиком.
/// Раньше up/cancel обрабатывался не полностью: cancelled-касание не
/// приходило как up, `_activePointers` оставался > 0, `_multiTouch`
/// залипал в true — двойной тап не работал до закрытия экрана
/// (U1-T-VIEWER-CANCEL).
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

  /// Окно двойного тапа между тапами (значение DoubleTapRecognizer —
  /// kDoubleTapTimeout).
  static const Duration _doubleTapMaxDelay = Duration(milliseconds: 300);

  /// Минимальная пауза между тапами (kDoubleTapMinTime) — отсекает
  /// «двоение» от дребезга и случайных соседних касаний.
  static const Duration _doubleTapMinDelay = Duration(milliseconds: 40);

  /// Максимальное расстояние между тапами одной пары (kDoubleTapSlop).
  static const double _doubleTapSlop = 100.0;

  /// Смещение пальца, после которого касание считается перетаскиванием,
  /// а не тапом (kTouchSlop).
  static const double _tapSlop = 18.0;

  final TransformationController _transform = TransformationController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _matrixAnim;

  // --- Состояние ручного распознавания двойного тапа (J5-fix-tests) ---

  /// Сколько указателей сейчас в теле просмотра.
  int _activePointers = 0;

  /// В текущей сессии было больше одного пальца (пинч) — её завершение
  /// тапом не считается.
  bool _multiTouch = false;

  /// Ап второй части пары уже отработан зумом и не начинает новую пару
  /// (иначе тройной тап читался бы как ещё один двойной).
  bool _skipNextUp = false;

  /// Позиция и метка последнего завершённого одиночного тапа.
  Offset? _lastTapPosition;
  Duration? _lastTapTime;

  /// Позиция down единственного активного пальца (отсечение драгов).
  Offset? _activeDownPosition;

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

  /// Сырой pointer down в теле просмотра. [position] — локальные
  /// координаты слушателя (при исходном масштабе они же — координаты
  /// вьюпорта), [timeStamp] — метка события (в тестах продвигается
  /// tester.pump по фейковым часам).
  void _handlePointerDown(Offset position, Duration timeStamp) {
    _activePointers += 1;
    if (_activePointers > 1) {
      _multiTouch = true; // второй палец — пинч, а не второй тап
      return;
    }
    _activeDownPosition = position;

    final Offset? lastPos = _lastTapPosition;
    final Duration? lastTime = _lastTapTime;
    _lastTapPosition = null;
    _lastTapTime = null;
    if (lastPos == null || lastTime == null) return;

    final Duration delta = timeStamp - lastTime;
    if (delta < _doubleTapMinDelay || delta > _doubleTapMaxDelay) return;
    if ((position - lastPos).distance > _doubleTapSlop) return;

    _skipNextUp = true;
    _zoomAt(position);
  }

  /// Сырой pointer up в теле просмотра.
  void _handlePointerUp(Offset position, Duration timeStamp) {
    if (_activePointers > 0) _activePointers -= 1;
    if (_activePointers > 0) return; // пальцы ещё на экране (пинч)
    final bool wasMultiTouch = _multiTouch;
    _multiTouch = false;
    if (wasMultiTouch) return; // конец пинча тапом не считается
    if (_skipNextUp) {
      _skipNextUp = false;
      return;
    }
    final Offset? downPos = _activeDownPosition;
    _activeDownPosition = null;
    if (downPos == null) return;
    if ((position - downPos).distance > _tapSlop) return; // перетаскивание
    _lastTapPosition = position;
    _lastTapTime = timeStamp;
  }

  /// U1-fix-viewer: сырой pointer cancel в теле просмотра (системный
  /// жест «назад», перехват касания долгим нажатием, уход приложения).
  /// Отменённое касание up не приносит по определению, поэтому счётчики
  /// сессии сбрасываются ЦЕЛИКОМ: _activePointers = 0, _multiTouch =
  /// false, _skipNextUp = false, позиция down очищена. Без этого
  /// «залипший» указатель делал любой последующий тап частью мёртвой
  /// multi-touch-сессии — двойной тап переставал работать до закрытия
  /// экрана (U1-T-VIEWER-CANCEL).
  void _handlePointerCancel() {
    _activePointers = 0;
    _multiTouch = false;
    _skipNextUp = false;
    _activeDownPosition = null;
  }

  /// Двойной тап: из исходного состояния — плавный зум к ~2x с центром
  /// в точке тапа; из увеличенного — плавный возврат к fit (масштаб 1).
  void _zoomAt(Offset position) {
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
        // СЫРЫЕ события вместо GestureDetector.onDoubleTap: Listener
        // получает down/up/cancel всегда, независимо от того, кто
        // победил в жестовой арене (пан/скейл InteractiveViewer'а) —
        // см. класс-док.
        child: Listener(
          key: const ValueKey('fullscreen_image_double_tap'),
          onPointerDown: (event) =>
              _handlePointerDown(event.position, event.timeStamp),
          onPointerUp: (event) =>
              _handlePointerUp(event.position, event.timeStamp),
          onPointerCancel: (_) => _handlePointerCancel(),
          child: InteractiveViewer(
            key: const ValueKey('fullscreen_image_viewer'),
            transformationController: _transform,
            minScale: 0.5,
            maxScale: 5.0,
            panEnabled: true,
            // Ребёнок занимает весь вьюпорт: зона жеста и сам вьюер не
            // сжимаются до размера картинки, изображение вписывается в
            // экран (fit contain у вызывающих) — J5-fix-tests.
            child: SizedBox.expand(child: widget.child),
          ),
        ),
      ),
    );
  }
}
