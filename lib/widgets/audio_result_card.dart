// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import '../core/models/message_part.dart';
import '../theme.dart';

/// Состояние воспроизведения аудио (без видеополотна).
class AudioPlaybackState {
  final bool initialized;
  final bool isPlaying;
  final bool isCompleted;
  final bool hasError;
  final Duration duration;
  final Duration position;

  const AudioPlaybackState({
    this.initialized = false,
    this.isPlaying = false,
    this.isCompleted = false,
    this.hasError = false,
    this.duration = Duration.zero,
    this.position = Duration.zero,
  });

  AudioPlaybackState copyWith({
    bool? initialized,
    bool? isPlaying,
    bool? isCompleted,
    bool? hasError,
    Duration? duration,
    Duration? position,
  }) =>
      AudioPlaybackState(
        initialized: initialized ?? this.initialized,
        isPlaying: isPlaying ?? this.isPlaying,
        isCompleted: isCompleted ?? this.isCompleted,
        hasError: hasError ?? this.hasError,
        duration: duration ?? this.duration,
        position: position ?? this.position,
      );
}

/// Абстракция аудиоплеера: production-реализация использует video_player
/// ТОЛЬКО как движок воспроизведения (без виджета VideoPlayer — чёрного
/// видеополотна нет). Тест может подменить реализацию.
abstract class AudioPlayback {
  ValueListenable<AudioPlaybackState> get state;
  Future<void> initialize();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

typedef AudioPlaybackFactory = AudioPlayback Function(
  String source, {
  required bool isLocal,
});

/// Тестовый шов: подмена аудиоплеера в widget-тестах. null — обычный
/// video_player.
AudioPlaybackFactory? audioPlaybackFactoryOverride;

class _VideoPlayerAudioPlayback implements AudioPlayback {
  final VideoPlayerController _controller;
  final ValueNotifier<AudioPlaybackState> _state =
      ValueNotifier<AudioPlaybackState>(const AudioPlaybackState());

  _VideoPlayerAudioPlayback(String source, {required bool isLocal})
      : _controller = isLocal
            ? VideoPlayerController.file(File(source))
            : VideoPlayerController.networkUrl(Uri.parse(source)) {
    _controller.addListener(_sync);
  }

  @override
  ValueListenable<AudioPlaybackState> get state => _state;

  @override
  Future<void> initialize() async {
    await _controller.initialize();
    _sync();
  }

  void _sync() {
    final v = _controller.value;
    final dur = v.duration;
    final pos = v.position;
    final completed = v.isInitialized &&
        dur > Duration.zero &&
        pos >= dur &&
        !v.isPlaying;
    _state.value = AudioPlaybackState(
      initialized: v.isInitialized,
      isPlaying: v.isPlaying,
      isCompleted: completed,
      hasError: v.hasError,
      duration: dur,
      position: pos,
    );
  }

  @override
  Future<void> play() async {
    await _controller.play();
    _sync();
  }

  @override
  Future<void> pause() async {
    await _controller.pause();
    _sync();
  }

  @override
  Future<void> seek(Duration position) async {
    await _controller.seekTo(position);
    _sync();
  }

  @override
  Future<void> dispose() async {
    _controller.removeListener(_sync);
    await _controller.dispose();
    _state.dispose();
  }
}

/// Форматирование длительности по данным плеера: мм:сс (или чч:мм:сс).
String formatAudioDuration(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// Аудиокарточка результата озвучки: play/pause, длительность из плеера,
/// сохранение и системный share. Видеополотно/VideoPlayerCard не
/// используется вовсе; недоступный файл рисуется как честная заглушка.
class AudioResultCard extends StatefulWidget {
  final AudioPart part;
  final Palette palette;

  /// Готовый плеер (тест). null — создаётся video_player-движок.
  final AudioPlayback? playback;

  /// Действия (тестовый шов): по умолчанию сохраняем/делимся ТЕМ ЖЕ
  /// файлом без новой генерации.
  final Future<void> Function(String source)? onSave;
  final Future<void> Function(String source)? onShare;

  const AudioResultCard({
    super.key,
    required this.part,
    required this.palette,
    this.playback,
    this.onSave,
    this.onShare,
  });

  @override
  State<AudioResultCard> createState() => _AudioResultCardState();
}

class _AudioResultCardState extends State<AudioResultCard> {
  late final String _source;
  AudioPlayback? _playback;
  AudioPlaybackState _state = const AudioPlaybackState();
  bool _unavailable = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _source = _sourceOf(widget.part);
    _unavailable = _isUnavailable(_source);
    if (_unavailable) return;
    final playback = widget.playback ??
        audioPlaybackFactoryOverride?.call(
          _source,
          isLocal: widget.part.isLocal,
        ) ??
        _VideoPlayerAudioPlayback(
          _source,
          isLocal: widget.part.isLocal,
        );
    _playback = playback;
    _state = playback.state.value;
    playback.state.addListener(_onPlaybackChanged);
    unawaited(_initialize());
  }

  String _sourceOf(AudioPart part) {
    final raw = part.isLocal
        ? (part.localPath ?? '').trim()
        : (part.remoteUrl ?? '').trim();
    if (part.isLocal && raw.startsWith('file://')) {
      try {
        return Uri.parse(raw).toFilePath();
      } catch (_) {
        return raw.replaceFirst(RegExp(r'^file://'), '');
      }
    }
    return raw;
  }

  bool _isUnavailable(String source) {
    if (source.isEmpty) return true;
    if (widget.part.isLocal) return !File(source).existsSync();
    final low = source.toLowerCase();
    return !(low.startsWith('http://') || low.startsWith('https://'));
  }

  Future<void> _initialize() async {
    final p = _playback;
    if (p == null) return;
    try {
      await p.initialize();
      if (!mounted) return;
      setState(() => _state = p.state.value);
    } catch (_) {
      if (!mounted) return;
      setState(() => _unavailable = true);
    }
  }

  void _onPlaybackChanged() {
    if (!mounted) return;
    final p = _playback;
    if (p == null) return;
    setState(() => _state = p.state.value);
  }

  @override
  void dispose() {
    final p = _playback;
    if (p != null) {
      p.state.removeListener(_onPlaybackChanged);
      unawaited(p.dispose());
    }
    super.dispose();
  }

  Future<void> _togglePlay() async {
    final p = _playback;
    if (p == null) return;
    if (_state.isPlaying) {
      await p.pause();
      return;
    }
    if (_state.isCompleted && _state.duration > Duration.zero) {
      await p.seek(Duration.zero);
    }
    await p.play();
  }

  Future<void> _handleSave() async {
    if (_busy || _source.isEmpty) return;
    setState(() => _busy = true);
    try {
      final cb = widget.onSave;
      if (cb != null) {
        await cb(_source);
      } else {
        await saveAudioResultToDevice(context, _source);
      }
    } catch (_) {
      _snack('Не удалось сохранить аудио');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleShare() async {
    if (_busy || _source.isEmpty) return;
    setState(() => _busy = true);
    try {
      final cb = widget.onShare;
      if (cb != null) {
        await cb(_source);
      } else {
        await shareAudioResult(context, _source);
      }
    } catch (_) {
      _snack('Не удалось поделиться аудио');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final unavailable = _unavailable || _state.hasError;
    final total = _state.duration;
    final pos = _state.position;
    final totalMs = total.inMilliseconds;
    final progress = totalMs > 0
        ? (pos.inMilliseconds.clamp(0, totalMs) / totalMs)
        : null;

    final Widget body;
    if (unavailable) {
      body = Row(
        children: [
          Icon(Icons.audiotrack_rounded, color: p.muted, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Аудио',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Аудио недоступно',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ],
            ),
          ),
        ],
      );
    } else {
      final initialized = _state.initialized;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('audio_play_pause'),
                tooltip: _state.isPlaying ? 'Пауза' : 'Воспроизвести',
                iconSize: 30,
                color: p.accent,
                onPressed: initialized ? _togglePlay : null,
                icon: Icon(
                  _state.isPlaying
                      ? Icons.pause_circle_filled_rounded
                      : Icons.play_circle_fill_rounded,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Аудио',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      initialized
                          ? '${formatAudioDuration(pos)} / '
                              '${formatAudioDuration(total)}'
                          : 'Загрузка…',
                      style: TextStyle(fontSize: 12, color: p.muted),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('audio_save'),
                tooltip: 'Сохранить',
                icon: Icon(Icons.download_rounded, color: p.muted),
                onPressed: _busy ? null : _handleSave,
              ),
              IconButton(
                key: const ValueKey('audio_share'),
                tooltip: 'Поделиться',
                icon: Icon(Icons.share_rounded, color: p.muted),
                onPressed: _busy ? null : _handleShare,
              ),
            ],
          ),
          if (initialized && total > Duration.zero)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                color: p.accent,
                backgroundColor: p.border,
              ),
            ),
        ],
      );
    }

    return Container(
      key: const ValueKey('audio_result_card'),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: body,
    );
  }
}

/// Чтение байтов источника аудио (локальный файл, http(s) или data URL).
Future<Uint8List> _readAudioBytes(String source) async {
  final s = source.trim();
  if (s.startsWith('data:')) {
    final comma = s.indexOf(',');
    if (comma < 0) throw const FormatException('bad data url');
    return Uint8List.fromList(base64Decode(s.substring(comma + 1)));
  }
  if (s.startsWith('http://') || s.startsWith('https://')) {
    final resp =
        await http.get(Uri.parse(s)).timeout(const Duration(seconds: 60));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    return resp.bodyBytes;
  }
  final path = s.startsWith('file://')
      ? Uri.parse(s).toFilePath()
      : s.replaceFirst(RegExp(r'^file://'), '');
  return File(path).readAsBytes();
}

String _audioMimeFor(String source) {
  final clean = source.split('?').first.toLowerCase();
  if (clean.endsWith('.wav')) return 'audio/wav';
  if (clean.endsWith('.m4a') || clean.endsWith('.mp4')) return 'audio/mp4';
  if (clean.endsWith('.aac')) return 'audio/aac';
  if (clean.endsWith('.ogg') || clean.endsWith('.oga')) return 'audio/ogg';
  if (clean.endsWith('.opus')) return 'audio/ogg';
  if (clean.endsWith('.flac')) return 'audio/flac';
  if (clean.startsWith('data:audio/')) {
    final comma = clean.indexOf(';');
    if (comma > 'data:'.length) return clean.substring('data:'.length, comma);
  }
  return 'audio/mpeg';
}

String _audioFileName(String source) {
  final clean = source.trim();
  var base = '';
  if (!clean.startsWith('data:')) {
    try {
      final uri = Uri.tryParse(clean);
      base = uri != null && uri.path.isNotEmpty
          ? uri.path.split('/').last
          : clean.split('/').last;
    } catch (_) {
      base = clean.split('/').last;
    }
    base = base.replaceAll(r'\', '/').split('/').last;
  }
  if (base.isEmpty || !base.contains('.')) {
    final mime = _audioMimeFor(clean);
    final ext = mime.contains('wav')
        ? 'wav'
        : mime.contains('mp4')
            ? 'm4a'
            : mime.contains('aac')
                ? 'aac'
                : mime.contains('ogg')
                    ? 'ogg'
                    : mime.contains('flac')
                        ? 'flac'
                        : 'mp3';
    base = 'audio_${DateTime.now().millisecondsSinceEpoch}.$ext';
  }
  return base;
}

/// Сохранение аудио на устройство тем же файлом, без новой генерации.
Future<void> saveAudioResultToDevice(
  BuildContext context,
  String source,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  try {
    final bytes = await _readAudioBytes(source);
    if (bytes.isEmpty) throw Exception('empty audio');
    final fileName = _audioFileName(source);
    var savedPath = '';
    final picked = await FilePicker.platform.saveFile(
      dialogTitle: 'Сохранить аудио',
      fileName: fileName,
      type: FileType.audio,
      bytes: bytes,
    );
    if (picked != null && picked.trim().isNotEmpty) {
      savedPath = picked.trim();
    }
    if (savedPath.isEmpty) {
      Directory? dir;
      try {
        dir = await getDownloadsDirectory();
      } catch (_) {}
      dir ??= await getApplicationDocumentsDirectory();
      final out = File('${dir.path}/$fileName');
      await out.writeAsBytes(bytes, flush: true);
      savedPath = out.path;
    }
    snack('Аудио сохранено: $fileName');
  } catch (_) {
    snack('Не удалось сохранить аудио');
  }
}

/// Системный share того же аудиофайла (без новой генерации).
Future<void> shareAudioResult(
  BuildContext context,
  String source,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void snack(String text) {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  try {
    final s = source.trim();
    File? file;
    if (!s.startsWith('http://') &&
        !s.startsWith('https://') &&
        !s.startsWith('data:')) {
      final path = s.startsWith('file://')
          ? Uri.parse(s).toFilePath()
          : s.replaceFirst(RegExp(r'^file://'), '');
      final local = File(path);
      if (await local.exists()) {
        file = local;
      }
    }
    if (file == null) {
      final bytes = await _readAudioBytes(s);
      final dir = await getTemporaryDirectory();
      final tmp = File('${dir.path}/${_audioFileName(s)}');
      await tmp.writeAsBytes(bytes, flush: true);
      file = tmp;
    }
    final mime = _audioMimeFor(file.path);
    // ignore: deprecated_member_use
    await Share.shareXFiles(
      <XFile>[XFile(file.path, mimeType: mime)],
      text: 'Аудио из GenTech Chat',
    );
  } catch (_) {
    snack('Не удалось поделиться аудио');
  }
}
