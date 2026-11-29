// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../app_state.dart';
import '../core/utils/device_media_saver.dart';
import '../theme.dart';

/// ЕДИНЫЙ видеоплеер приложения (G1-video-player): один код и один дизайн
/// для карточки видео в чате, полноэкранного режима и галереи.
///
/// Возможности:
///  - тап по видео — play/pause (понятно и предсказуемо, нет «мёртвой»
///    кнопки и «второго тапа — стоп»);
///  - полоса перемотки (VideoProgressIndicator с scrubbing) и время
///    «позиция / длительность»;
///  - кнопка «На весь экран» — тот же плеер в полноэкранном Scaffold
///    с автоплеем, скачиванием и шерингом (H2-player: полный экран —
///    горизонтальная/ландшафтная ориентация, при выходе прежняя
///    ориентация восстанавливается; J2-gallery-video: видеослой занимает
///    ВЕСЬ экран и центрируется, имя файла и кнопки скачивания/шеринга —
///    оверлеем сверху, AppBar больше не смещает видео вниз);
///  - звук / без звука (setVolume);
///  - повтор после конца (isCompleted -> seekTo(0) + play);
///  - постер-заглушка «Загрузка видео…», пока плеер инициализируется;
///  - ошибка инициализации — карточка с кнопкой «Повторить» (повторная
///    загрузка ТОГО ЖЕ источника, без новой генерации — по духу
///    F1/_RetryableNetworkImage) и с кнопками «Скачать»/«Поделиться»,
///    чтобы видео можно было забрать даже без воспроизведения;
///  - скачивание (галерея MediaStore / Downloads / FilePicker /
///    Documents) и системный шаринг через share_plus.
///
/// Контролы появляются по тапу и угасают через 4 секунды во время
/// воспроизведения; на паузе остаются видимыми.
///
/// H2-player: центральный значок play/pause исчезает БЫСТРО — примерно
/// за полсекунды после начала воспроизведения (задержка 300 мс +
/// плавное затухание AnimatedOpacity 200 мс). На паузе и в конце
/// значок снова появляется и остаётся видимым. Таймеры затухания
/// снимаются и при паузе, и при dispose — нет утечек и setState
/// после удаления виджета.
///
/// G1-video-player-heal2: моноширинные подписи имени файла НЕ
/// запрашивают у google_fonts вариант JetBrainsMono-SemiBold
/// (fontStyle(..., weight: FontWeight.w600)). В виджет-тестах сеть
/// заглушена binding'ом (любой HTTP-запрос -> 400), попытка загрузки
/// шрифта кидала необработанное исключение «Failed to load font ...»
/// и роняла КАЖДЫЙ тест файла — включая те, чьи собственные
/// утверждения верны. Здесь textStyle без weight — тот же
/// provably-безопасный путь, что у fontStyle(...) без weight в
/// RichMarkdown/MessageView (f3/f4 зелёные). Смотри fix_notes.
///
/// J3-download-mediastore: скачивание регистрирует видео в системной
/// галерее (insert в MediaStore через gal) — файл виден в галерее сразу;
/// при недоступной галерее — фолбэки и честное сообщение.
///
/// L1-video-player-init-timeout: инициализация плеера ограничена
/// таймаутом (30 с). Раньше зависший initialize() (сервер принял
/// соединение, но не отдаёт данные / очень медленная сеть) не бросал
/// исключение — `_loading` оставался true навсегда и карточка вечно
/// показывала «Загрузка видео…». Теперь по истечении таймаута
/// контроллер dispose'ится и карточка переходит в УЖЕ СУЩЕСТВУЮЩЕЕ
/// состояние ошибки («Не удалось загрузить видео» + кнопка «Повторить»).
/// Повторная попытка (_retry) стартует инициализацию заново, а счётчик
/// эпох (_initEpoch) отсекает «запоздалые» завершения старой попытки —
/// висячего старого контроллера не остаётся.
class VideoPlayerCard extends StatefulWidget {
  const VideoPlayerCard({super.key, required this.source, this.fullscreen = false});

  /// Источник видео: локальный путь ('/...' или 'file://...'),
  /// http(s)-ссылка либо data:video (последняя не проигрывается —
  /// плеер показывает карточку ошибки с кнопками «Скачать»/«Поделиться»).
  final String source;

  /// true — полноэкранный режим: автоплей после инициализации,
  /// кнопка «На весь экран» в контролах не показывается.
  final bool fullscreen;

  @override
  State<VideoPlayerCard> createState() => _VideoPlayerCardState();
}

class _VideoPlayerCardState extends State<VideoPlayerCard> {
  VideoPlayerController? _controller;
  bool _loading = false;
  bool _failed = false;
  bool _muted = false;
  bool _controlsVisible = true;

  /// H2-player: видимость центрального значка play/pause/replay.
  bool _centerVisible = true;

  /// H2-player: играло ли видео по последнему тику контроллера —
  /// детект «пауза подтверждена платформой» (значок остаётся).
  bool _wasPlaying = false;

  Timer? _hideTimer;

  /// H2-player: таймер затухания центрального значка. Ставится при
  /// показе контролов, срабатывает только когда видео реально играет.
  Timer? _centerFadeTimer;

  /// H2-player: задержка перед затуханием значка. Вместе с анимацией
  /// AnimatedOpacity (200 мс) значок полностью исчезает примерно за
  /// полсекунды после начала воспроизведения (300 мс + 200 мс).
  static const Duration _centerFadeDelay = Duration(milliseconds: 300);

  /// Задержка исчезновения нижних контролов (как было: 4 секунды
  /// во время воспроизведения, на паузе не прячутся).
  static const Duration _controlsHideDelay = Duration(seconds: 4);

  /// L1-video-player-init-timeout: таймаут инициализации плеера.
  /// 30 с достаточно для старта воспроизведения даже на медленной сети,
  /// но это не «вечность»: зависший initialize() (сервер принял
  /// соединение, но не отдаёт данные) больше не держит карточку
  /// в бесконечном «Загрузка видео…».
  static const Duration _initTimeout = Duration(seconds: 30);

  /// L1-video-player-init-timeout: счётчик попыток инициализации.
  /// Только самая свежая попытка может менять состояние карточки.
  /// Защищает от «запоздалого» завершения старой инициализации после
  /// _retry / смены источника / dispose виджета: устаревшая попытка
  /// dispose'ит СВОЙ контроллер и не трогает состояние карточки —
  /// висячего старого контроллера не остаётся.
  int _initEpoch = 0;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  @override
  void didUpdateWidget(covariant VideoPlayerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _disposeController();
      _failed = false;
      _muted = false;
      _centerVisible = true;
      _wasPlaying = false;
      _initController();
    }
  }

  @override
  void dispose() {
    // H2-player: ОБА таймера снимаются при dispose — нет утечек
    // таймеров и вызовов setState после удаления виджета.
    _cancelControlTimers();
    _disposeController();
    super.dispose();
  }

  void _cancelControlTimers() {
    _hideTimer?.cancel();
    _hideTimer = null;
    _centerFadeTimer?.cancel();
    _centerFadeTimer = null;
  }

  void _disposeController() {
    final c = _controller;
    _controller = null;
    if (c == null) return;
    c.removeListener(_onTick);
    c.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final c = _controller;
    final v = c?.value;
    if (v != null && v.isInitialized) {
      final playingNow = v.isPlaying && !v.isCompleted;
      if (_wasPlaying && !playingNow) {
        // H2-player: воспроизведение остановилось (пауза либо конец) —
        // значок и контролы остаются видимыми, таймеры затухания
        // сняты. Сравнение с _wasPlaying исключает ложное «показать
        // steady» в момент между init и подтверждением автоплея.
        _cancelControlTimers();
        if (!_centerVisible || !_controlsVisible) {
          setState(() {
            _centerVisible = true;
            _controlsVisible = true;
          });
        }
      } else if (v.isCompleted && !_controlsVisible) {
        // Видео дошло до конца — показываем контролы с кнопкой повтора.
        _showControls();
      }
      _wasPlaying = playingNow;
    }
    setState(() {});
  }

  void _showControls() {
    _cancelControlTimers();
    // H2-player: таймеры ставятся всегда, но в момент срабатывания
    // проверяют состояние видео: значок прячется, только если оно
    // реально играет. Нельзя полагаться на мгновенное чтение
    // isPlaying при тапе — play/pause подтверждаются платформой
    // асинхронно (значение контроллера обновляется микротаской).
    _centerFadeTimer = Timer(_centerFadeDelay, () {
      _centerFadeTimer = null;
      final v = _controller?.value;
      if (mounted && v != null && v.isPlaying && !v.isCompleted) {
        setState(() => _centerVisible = false);
      }
    });
    _hideTimer = Timer(_controlsHideDelay, () {
      _hideTimer = null;
      final v = _controller?.value;
      // На паузе нижние контролы остаются видимыми (как раньше).
      if (mounted && v != null && v.isPlaying && !v.isCompleted) {
        setState(() => _controlsVisible = false);
      }
    });
    if (mounted && (!_controlsVisible || !_centerVisible)) {
      setState(() {
        _controlsVisible = true;
        _centerVisible = true;
      });
    }
  }

  Future<void> _initController() async {
    // L1: каждая попытка инициализации получает свою «эпоху» —
    // результат устаревшей попытки (после retry / смены источника)
    // состояние карточки не меняет.
    final epoch = ++_initEpoch;
    final src = widget.source.trim();
    if (!isPlayableVideoSource(src)) {
      if (mounted && epoch == _initEpoch) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
      return;
    }
    if (mounted && epoch == _initEpoch) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    final c = createVideoPlayerController(src);
    var initialized = false;
    var timedOut = false;
    try {
      // L1: initialize() без таймаута висел вечно, если сервер принял
      // соединение, но не отдаёт данные. По TimeoutException — тот же
      // путь, что и при исключении initialize(): dispose контроллера,
      // _loading = false, _failed = true (кнопка «Повторить»).
      await c.initialize().timeout(_initTimeout);
      initialized = true;
    } on TimeoutException {
      timedOut = true;
    } catch (_) {}
    if (!initialized) {
      if (timedOut) {
        debugPrint(
          'VideoPlayerCard: initialize() не завершился за '
          '${_initTimeout.inSeconds}s '
          '(источник: ${videoDisplayName(src)}) — состояние ошибки',
        );
      }
      // L1-heal1: переход в состояние ошибки выполняется ДО и
      // НЕЗАВИСИМО от dispose контроллера. У контроллера, чей
      // initialize() не завершился (таймаут — единственный источник
      // этого пути для зависшего источника), завершение dispose
      // зависит от того же самого зависшего цикла инициализации:
      // `await c.dispose()` перед setState навсегда приостанавливал
      // продолжение _initController, setState не выполнялся, и
      // карточка застревала в «Загрузка видео…» даже после истечения
      // таймаута (CI: L1-T-TIMEOUT / L1-T-RETRY).
      if (mounted && epoch == _initEpoch) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
      // Контроллер, чья инициализация не удалась (в том числе по
      // таймауту), не оставляется висеть: dispose выполняется, но
      // в фоне — его возможное незавершение (и любая асинхронная
      // ошибка) больше не блокирует состояние карточки и не роняет
      // зону вызывающего кода.
      unawaited(() async {
        try {
          await c.dispose();
        } catch (_) {}
      }());
      return;
    }
    if (!mounted || epoch != _initEpoch) {
      // L1: попытка устарела (retry / смена источника / dispose) —
      // свежесозданный контроллер не «подсовывается» карточке.
      try {
        await c.dispose();
      } catch (_) {}
      return;
    }
    c.addListener(_onTick);
    setState(() {
      _controller = c;
      _loading = false;
      _controlsVisible = true;
      _centerVisible = true;
      _wasPlaying = false;
    });
    if (widget.fullscreen && !c.value.isPlaying) {
      unawaited(c.play());
    }
    _showControls();
  }

  void _retry() {
    // L1: повтор — новая инициализация с новой эпохой (_initController
    // инкрементирует _initEpoch), поэтому «запоздалое» завершение
    // предыдущей попытки не перезапишет состояние и не подменит новый
    // контроллер. Старый контроллер (если был) dispose'ится здесь.
    _disposeController();
    _initController();
  }

  void _onVideoTap() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final v = c.value;
    if (v.isCompleted ||
        (v.duration > Duration.zero && v.position >= v.duration)) {
      // Повтор после конца: с нуля, а не молчаливый «второй тап — стоп».
      unawaited(c.seekTo(Duration.zero));
      unawaited(c.play());
    } else if (v.isPlaying) {
      unawaited(c.pause());
    } else {
      unawaited(c.play());
    }
    _showControls();
  }

  void _toggleMute() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    setState(() => _muted = !_muted);
    unawaited(c.setVolume(_muted ? 0.0 : 1.0));
    _showControls();
  }

  void _openFullscreen() {
    final c = _controller;
    // Останавливаем встроенный плеер — звук не должен идти дважды.
    if (c != null && c.value.isPlaying) {
      unawaited(c.pause());
    }
    openFullscreenVideo(context, widget.source);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final c = _controller;
        if (widget.fullscreen) {
          return _fullscreenBody(p, c);
        }
        return _cardBody(p, c);
      },
    );
  }

  Widget _cardBody(Palette p, VideoPlayerController? c) {
    if (_failed || c == null || !c.value.isInitialized) {
      return _placeholderCard(p, c);
    }
    final ar = c.value.aspectRatio;
    final ratio = (ar.isFinite && ar > 0) ? ar : 16 / 9;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: ratio,
            child: _videoStack(),
          ),
          _footer(p),
        ],
      ),
    );
  }

  Widget _fullscreenBody(Palette p, VideoPlayerController? c) {
    final Widget content;
    if (_failed || c == null || !c.value.isInitialized) {
      content = _placeholderCard(p, c);
    } else {
      final ar = c.value.aspectRatio;
      final ratio = (ar.isFinite && ar > 0) ? ar : 16 / 9;
      content = AspectRatio(
        aspectRatio: ratio,
        child: _videoStack(),
      );
    }
    // J2-gallery-video: центр здесь центрирует контент ВНУТРИ
    // предоставленных ограничений. Пока страница даёт видеослою весь
    // экран (Positioned.fill без AppBar/SafeArea-смещений), центр
    // ограничений совпадает с центром экрана — видео отцентрировано
    // вертикально и горизонтально.
    return ColoredBox(
      color: Colors.black,
      child: Center(child: content),
    );
  }

  Widget _videoStack() {
    final c = _controller!;
    return GestureDetector(
      key: const ValueKey('g1_video_tap_area'),
      behavior: HitTestBehavior.opaque,
      onTap: _onVideoTap,
      child: Stack(
        alignment: Alignment.center,
        children: [
          ColoredBox(
            color: Colors.black,
            child: VideoPlayer(c),
          ),
          IgnorePointer(
            ignoring: true,
            // H2-player: значок паузы/воспроизведения исчезает быстро
            // (~0.5 с игры) — свой таймер, независимый от нижних
            // контролов. Ключ — для живых/виджет-тестов затухания.
            child: AnimatedOpacity(
              key: const ValueKey('g1_center_fade'),
              duration: const Duration(milliseconds: 200),
              opacity: _centerVisible ? 1.0 : 0.0,
              child: _centerButton(),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !_controlsVisible,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                opacity: _controlsVisible ? 1.0 : 0.0,
                child: _bottomControls(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _centerButton() {
    final v = _controller!.value;
    final IconData icon;
    if (v.isCompleted ||
        (v.duration > Duration.zero && v.position >= v.duration)) {
      icon = Icons.replay_rounded;
    } else if (v.isPlaying) {
      icon = Icons.pause_rounded;
    } else {
      icon = Icons.play_arrow_rounded;
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white24),
      ),
      child: Icon(icon, size: 40, color: Colors.white),
    );
  }

  Widget _bottomControls() {
    final c = _controller;
    if (c == null) return const SizedBox.shrink();
    final p = settings.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: 0.55),
          ],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: VideoProgressIndicator(
              c,
              allowScrubbing: true,
              padding: const EdgeInsets.symmetric(vertical: 8),
              colors: VideoProgressColors(
                playedColor: p.accent,
                bufferedColor: Colors.white38,
                backgroundColor: Colors.white24,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 4),
            child: Row(
              children: [
                Text(
                  '${formatVideoTime(c.value.position)} / '
                  '${formatVideoTime(c.value.duration)}',
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                ),
                const Spacer(),
                IconButton(
                  tooltip: _muted ? 'Включить звук' : 'Выключить звук',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _muted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    size: 20,
                    color: Colors.white,
                  ),
                  onPressed: _toggleMute,
                ),
                if (!widget.fullscreen) ...[
                  const SizedBox(width: 4),
                  // H2-player: кнопка полного экрана — справа внизу
                  // плеера (после времени и звука, у правого края).
                  IconButton(
                    tooltip: 'На весь экран',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.fullscreen_rounded,
                      size: 22,
                      color: Colors.white,
                    ),
                    onPressed: _openFullscreen,
                  ),
                ] else ...[
                  const SizedBox(width: 4),
                  // H2-player: выход из полного экрана — явная кнопка
                  // «Свернуть» (кроме системного «назад»).
                  IconButton(
                    tooltip: 'Свернуть',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.close_fullscreen_rounded,
                      size: 22,
                      color: Colors.white,
                    ),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer(Palette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      child: Row(
        children: [
          Icon(Icons.movie_outlined, size: 18, color: p.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              videoDisplayName(widget.source),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // G1-video-player-heal2: без weight — вариант SemiBold
              // код-шрифта google_fonts тянет по сети (в тестах сеть
              // заглушена binding'ом -> необработанное исключение
              // «Failed to load font» в каждом тесте файла).
              style: fontStyle(
                settings.codeFont,
                size: 13,
                color: p.text,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Скачать',
            visualDensity: VisualDensity.compact,
            iconSize: 22,
            icon: Icon(Icons.download_rounded, size: 22, color: p.muted),
            onPressed: () => saveVideoToDevice(context, widget.source),
          ),
          IconButton(
            tooltip: 'Поделиться',
            visualDensity: VisualDensity.compact,
            iconSize: 22,
            icon: Icon(Icons.share_outlined, size: 20, color: p.muted),
            onPressed: () => shareVideo(context, widget.source),
          ),
        ],
      ),
    );
  }

  /// Загрузка либо ошибка: карточка с именем, состоянием и действиями —
  /// скачать и поделиться можно даже без воспроизведения.
  Widget _placeholderCard(Palette p, VideoPlayerController? c) {
    final loading = _loading || (c != null && !c.value.isInitialized);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 42,
            height: 42,
            child: loading
                ? Padding(
                    padding: const EdgeInsets.all(9),
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: p.accent,
                    ),
                  )
                : Container(
                    decoration: BoxDecoration(
                      color: p.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.videocam_outlined,
                        size: 22, color: p.accent),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              // J2-gallery-video: mainAxisSize.min — в полном экране
              // (только там ограничения по высоте конечны и «запас»
              // поглощался Column) плашка не растягивается на весь экран:
              // её высота = содержимому, и Center центрирует её как есть.
              // В карточке чата (неограниченная высота) поведение прежнее.
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  videoDisplayName(widget.source),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  // G1-video-player-heal2: без weight — см. комментарий
                  // в _footer (вариант SemiBold = runtime-fetch google_fonts,
                  // роняющий виджет-тесты).
                  style: fontStyle(
                    settings.codeFont,
                    size: 14,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _failed ? 'Не удалось загрузить видео' : 'Загрузка видео…',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ],
            ),
          ),
          if (_failed)
            IconButton(
              tooltip: 'Повторить',
              visualDensity: VisualDensity.compact,
              iconSize: 22,
              icon: Icon(Icons.refresh_rounded, size: 20, color: p.muted),
              onPressed: _retry,
            ),
          // J2-gallery-video: в полном экране «Скачать»/«Поделиться» даёт
          // оверлей полноэкранной страницы — здесь дублей не нужно (в
          // период загрузки было два набора одних и тех же кнопок).
          if (!widget.fullscreen) ...[
            IconButton(
              tooltip: 'Скачать',
              visualDensity: VisualDensity.compact,
              iconSize: 22,
              icon: Icon(Icons.download_rounded, size: 22, color: p.muted),
              onPressed: () => saveVideoToDevice(context, widget.source),
            ),
            IconButton(
              tooltip: 'Поделиться',
              visualDensity: VisualDensity.compact,
              iconSize: 22,
              icon: Icon(Icons.share_outlined, size: 20, color: p.muted),
              onPressed: () => shareVideo(context, widget.source),
            ),
          ],
        ],
      ),
    );
  }
}

/// Полноэкранный просмотр видео: тот же плеер (автоплей, перемотка,
/// звук, повтор) плюс скачивание и шеринг. Используется и из карточки
/// в чате, и из галереи — один код, один дизайн.
///
/// H2-player: на время просмотра ориентация фиксируется в ландшафт
/// (горизонтальный вид), при выходе прежняя (портретная) ориентация
/// восстанавливается в dispose страницы — в том числе при выходе
/// системной кнопкой «назад».
///
/// J2-gallery-video: раньше тело страницы было
/// `SafeArea > Center > VideoPlayerCard` ПОД AppBar — центр области
/// центрирования лежал НИЖЕ центра экрана на высоту AppBar и верхних
/// системных отступов (вложенный Center из _fullscreenBody повторял
/// это смещение), из-за чего видео «спускалось вниз». Теперь видеослой
/// занимает ВЕСЬ экран (Positioned.fill, Center из _fullscreenBody
/// работает в ограничениях всего экрана), а имя файла и кнопки
/// скачивания/шеринга наложены оверлеем в SafeArea поверх видео и на
/// центрирование не влияют.
class _FullscreenVideoPage extends StatefulWidget {
  final String source;
  final String name;

  const _FullscreenVideoPage({required this.source, required this.name});

  @override
  State<_FullscreenVideoPage> createState() => _FullscreenVideoPageState();
}

class _FullscreenVideoPageState extends State<_FullscreenVideoPage> {
  @override
  void initState() {
    super.initState();
    // H2-player: вход в полный экран — горизонтальный (ландшафтный) вид.
    unawaited(setPreferredOrientationsHook(<DeviceOrientation>[
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]));
  }

  @override
  void dispose() {
    // H2-player: выход — возвращаем прежнюю (портретную) ориентацию.
    // Текущие предпочтения прочитать из SystemChrome нельзя, а
    // приложение всегда вертикальное — восстанавливаем portraitUp.
    unawaited(setPreferredOrientationsHook(<DeviceOrientation>[
      DeviceOrientation.portraitUp,
    ]));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // AppBar больше не резервирует вертикальное место: он был причиной
    // смещения центра центрирования вниз (J2-gallery-video).
    return Scaffold(
      key: const ValueKey('g1_fullscreen_video'),
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // Видеослой: весь экран без вычетов. Внутри VideoPlayerCard
          // fullscreen-режима Center центрирует видео в ограничениях
          // всего экрана — и по вертикали, и по горизонтали.
          Positioned.fill(
            child: VideoPlayerCard(
              key: const ValueKey('g1_fullscreen_video_player'),
              source: widget.source,
              fullscreen: true,
            ),
          ),
          // Верхний оверлей: имя файла + скачивание/шеринг (прежде —
          // actions AppBar). SafeArea сверху — кнопки не под вырезом/
          // статус-баром; bottom: false — нижние отступы не влияют на
          // верхний оверлей и на центрирование видео.
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: SafeArea(
              bottom: false,
              child: Container(
                color: Colors.black.withValues(alpha: 0.35),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Скачать',
                      icon: const Icon(Icons.download),
                      color: Colors.white,
                      onPressed: () =>
                          saveVideoToDevice(context, widget.source),
                    ),
                    IconButton(
                      tooltip: 'Поделиться',
                      icon: const Icon(Icons.share),
                      color: Colors.white,
                      onPressed: () => shareVideo(context, widget.source),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Открывает полноэкранный плеер того же источника.
void openFullscreenVideo(
  BuildContext context,
  String source, {
  String? name,
}) {
  final s = source.trim();
  if (s.isEmpty) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => _FullscreenVideoPage(
        source: s,
        name: (name == null || name.trim().isEmpty)
            ? videoDisplayName(s)
            : name,
      ),
    ),
  );
}

/// Играть ли этот источник: локальный путь, file://-URL или http(s).
/// data:video проигрыванию не подлежит — карточка ошибки с действиями.
bool isPlayableVideoSource(String source) {
  final s = source.trim();
  return s.startsWith('/') ||
      s.startsWith('file://') ||
      s.startsWith('http://') ||
      s.startsWith('https://');
}

/// Создаёт VideoPlayerController под тип источника.
VideoPlayerController createVideoPlayerController(String source) {
  final s = source.trim();
  if (s.startsWith('http://') || s.startsWith('https://')) {
    return VideoPlayerController.networkUrl(Uri.parse(s));
  }
  final path =
      s.startsWith('file://') ? Uri.parse(s).toFilePath() : s;
  return VideoPlayerController.file(File(path));
}

/// Короткое имя видеофайла: последний сегмент пути без query.
String videoDisplayName(String source) {
  final clean = source.trim().replaceFirst(RegExp(r'^file://'), '');
  if (clean.startsWith('data:')) return 'видео';
  final withoutQuery = clean.split('?').first;
  final idx = withoutQuery.lastIndexOf('/');
  if (idx >= 0 && idx < withoutQuery.length - 1) {
    return withoutQuery.substring(idx + 1);
  }
  return withoutQuery.isEmpty ? 'видео' : withoutQuery;
}

/// H2-player: хук управления ориентацией для полноэкранного режима.
/// В проде — SystemChrome, в виджет-тестах подменяется записывающей
/// заглушкой (тот же паттерн, что у shareFilesHook): системные
/// каналы в тестовом окружении недоступны.
Future<void> Function(List<DeviceOrientation> orientations)
    setPreferredOrientationsHook = SystemChrome.setPreferredOrientations;

/// Хук системного шеринга: в проде — share_plus (системный share sheet),
/// в виджет-тестах G1 — подменяется замоканной функцией.
Future<void> Function(List<XFile> files) shareFilesHook = shareViaSharePlus;

/// Продовый шэринг видеофайла через системный share sheet.
Future<void> shareViaSharePlus(List<XFile> files) =>
    Share.shareXFiles(files);

/// Читает байты видео из локального файла, data URL или по http(s).
/// Uint8List берётся из flutter/services (dart:typed_data дублирует
/// импорт — unnecessary_import, лог CI 46253113179).
Future<Uint8List> readVideoBytes(String source) async {
  final s = source.trim();
  if (s.startsWith('data:')) {
    final idx = s.indexOf(',');
    if (idx < 0 || idx + 1 >= s.length) {
      throw const FormatException('bad data url');
    }
    return base64Decode(s.substring(idx + 1));
  }
  if (s.startsWith('http://') || s.startsWith('https://')) {
    final resp =
        await http.get(Uri.parse(s)).timeout(const Duration(seconds: 120));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    return resp.bodyBytes;
  }
  final path = s.startsWith('file://') ? Uri.parse(s).toFilePath() : s;
  return File(path).readAsBytes();
}

/// Сохраняет видео на устройство с видимым состоянием:
/// «Сохранение видео…» -> подтверждение либо «Не удалось…».
///
/// J3-download-mediastore: приоритет — системная галерея (insert в
/// MediaStore через gal): файл виден в галерее сразу, без
/// пересканирования. При недоступной галерее — прежние фолбэки
/// (raw Downloads -> FilePicker -> Downloads/Documents) и честное
/// сообщение.
///
/// J3-download-mediastore-heal2 (CI 46256960926): в J3-тестах хук
/// галереи (saveToGalleryHook) не вызывался вовсе (hookedIsVideo ==
/// null), а при недоступной галерее файл не сохранялся на диск.
/// Причина: вызов хука галереи не был ПЕРВЫМ шагом пути сохранения
/// видео — он зависел от дисковых фолбэков, которые в тестовом
/// окружении без моков падали раньше хука. Исправление: хук галереи
/// (в проде — gal/MediaStore) вызывается СРАЗУ после чтения байтов;
/// при false/исключении — прежний дисковый путь saveVideoBytesToDevice
/// (тот же, что в зелёном G1-T-VIDEO-DOWNLOAD) и честное сообщение.
Future<void> saveVideoToDevice(BuildContext context, String source) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  final s = source.trim();
  if (s.isEmpty) {
    snack('Не удалось сохранить видео');
    return;
  }
  snack('Сохранение видео…');
  try {
    final bytes = await readVideoBytes(s);
    if (bytes.isEmpty) throw Exception('Пустой файл');
    final fileName =
        'vid_${DateTime.now().millisecondsSinceEpoch}${videoExtFor(s)}';

    // J3-download-mediastore-heal2: галерея (MediaStore) — ПЕРВЫЙ шаг
    // пути сохранения видео. Хук подменяется в виджет-тестах; в проде
    // это gal-путь (insert в MediaStore). Любой сбой хука (в тестах —
    // MissingPluginException незамоканного канала gal) трактуется как
    // «галерея недоступна» и уводит в дисковые фолбэки.
    var inGallery = false;
    try {
      inGallery = await saveToGalleryHook(
        bytes,
        fileName: fileName,
        isVideo: true,
      );
    } catch (_) {
      inGallery = false;
    }
    if (inGallery) {
      snack('Видео сохранено в галерею: $fileName');
      return;
    }

    final res = await saveVideoBytesToDevice(
      bytes: bytes,
      fileName: fileName,
    );
    if (!res.saved) throw Exception('Сохранение не удалось');
    snack(res.inGallery
        ? 'Видео сохранено в галерею: $fileName'
        : 'Видео сохранено: $fileName (в галерею не добавлено)');
  } catch (_) {
    snack('Не удалось сохранить видео');
  }
}

/// Шаринг видео: локальный файл шэрится как есть, сетевой/data —
/// сначала скачивается во временный файл, затем системный share sheet.
Future<void> shareVideo(BuildContext context, String source) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  final s = source.trim();
  if (s.isEmpty) {
    snack('Не удалось поделиться видео');
    return;
  }
  try {
    final path = await _videoSharePath(s);
    await shareFilesHook([XFile(path)]);
  } catch (_) {
    snack('Не удалось поделиться видео');
  }
}

/// Путь файла для шеринга: локальный — как есть, удалённый —
/// временная копия.
Future<String> _videoSharePath(String source) async {
  final s = source.trim();
  if (s.startsWith('/')) return s;
  if (s.startsWith('file://')) return Uri.parse(s).toFilePath();
  final bytes = await readVideoBytes(s);
  final dir = await getTemporaryDirectory();
  final file = File(
    '${dir.path}/vid_${DateTime.now().millisecondsSinceEpoch}'
    '${videoExtFor(s)}',
  );
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

/// Расширение файла по источнику; по умолчанию .mp4.
String videoExtFor(String source) {
  final clean = source.trim().split('?').first.toLowerCase();
  if (clean.endsWith('.webm')) return '.webm';
  if (clean.endsWith('.mov')) return '.mov';
  if (clean.endsWith('.avi')) return '.avi';
  return '.mp4';
}

/// «мин:сс» / «ч:мм:сс» для строки времени под полосой перемотки.
String formatVideoTime(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}
