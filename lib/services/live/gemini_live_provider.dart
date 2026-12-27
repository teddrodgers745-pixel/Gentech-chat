// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/security/endpoint_policy.dart';
import 'live_provider.dart';

/// Live-провайдер голосового режима на собственной реализации WebSocket
/// (BidiGenerateContent, Gemini Live API).
///
/// Протокол:
///  - connect: открываем WebSocket, отправляем setup с responseModalities AUDIO
///    и outputAudioTranscription; ждём setupComplete -> состояние 'listening';
///  - sendAudio: PCM16 16 кГц mono -> base64 -> realtimeInput.mediaChunks;
///    после 1.5 с тишины (RMS ниже порога) отправляем audioStreamEnd;
///  - приём: serverContent.modelTurn.parts[].inlineData.data (PCM16 24 кГц)
///    уходит в [audioStream]; turnComplete -> 'listening'. Микрофон не трогаем.
/// Ошибка Live-сессии с точным текстом от сервера: интерфейс показывает
/// его как есть, без обёрток вроде «Bad state».
class GeminiLiveException implements Exception {
  final String message;
  const GeminiLiveException(this.message);

  @override
  String toString() => message;
}

class GeminiLiveProvider extends LiveProvider {
  static const String _endpoint =
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1alpha.GenerativeService.BidiGenerateContent';

  /// Модель по умолчанию, если из настроек пользователя передана пустая строка.
  static const String defaultModelName =
      'gemini-2.5-flash-native-audio-preview-12-2025';

  static const Duration _connectTimeout = Duration(seconds: 20);
  static const Duration _silenceForStreamEnd = Duration(milliseconds: 1500);
  static const double _silenceRms = 0.01;

  /// Модель для setup-сообщения: задаётся в [connect] из настроек пользователя.
  String _modelName = defaultModelName;

  /// Сигналы прерывания (serverContent.interrupted): UI должен немедленно
  /// остановить воспроизведение, пока модель ещё «говорит».
  final StreamController<void> _interruptController =
      StreamController<void>.broadcast();

  /// Поток прерываний хода модели (бардж-ин пользователя).
  Stream<void> get interruptedStream => _interruptController.stream;

  /// Поток статусов хода для UI: 'speaking' — пришёл первый аудио-фрагмент
  /// хода модели, 'listening' — turnComplete (модель закончила говорить).
  final ValueNotifier<String> statusNotifier =
      ValueNotifier<String>('listening');

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSub;
  Completer<void>? _setupCompleter;
  bool _connected = false;
  String _apiKey = '';

  bool _streamEndSent = true;
  DateTime _lastVoiceAt = DateTime.now();

  final StreamController<List<int>> _audioController =
      StreamController<List<int>>.broadcast();

  /// Состояния сессии: 'listening' (готовность / конец хода модели),
  /// 'error' и 'closed' (соединение прервано).
  void Function(String state)? onState;

  /// Последняя ошибка в читаемом виде (без API-ключа).
  String lastError = '';

  @override
  Stream<List<int>> get audioStream => _audioController.stream;

  @override
  Future<void> connect(String apiKey, {String? modelName}) async {
    await disconnect();
    final key = apiKey.trim();
    if (key.isEmpty) {
      throw StateError('API-ключ не задан');
    }
    _apiKey = key;
    _modelName = _resolveModelName(modelName);
    _streamEndSent = true;
    _lastVoiceAt = DateTime.now();
    lastError = '';
    final setup = Completer<void>();
    _setupCompleter = setup;
    try {
      // pingInterval держит соединение живым во время долгого размышления
      // моделей extended-thinking (иначе сервер рвёт его по таймауту, 1006).
      // L49-A: ключ уходит только на точный хост Gemini Live API и
      // кодируется как query-параметр (не конкатенацией в URL).
      final endpoint = Uri.parse(_endpoint);
      if (!EndpointPolicy.isGoogleLiveUrl(_endpoint) ||
          endpoint.host != EndpointPolicy.googleLiveHost) {
        throw const GeminiLiveException(
          'Live недоступен: неверный адрес Google-подключения',
        );
      }
      final channel = IOWebSocketChannel.connect(
        endpoint.replace(
          queryParameters: <String, String>{'key': key},
        ),
        pingInterval: const Duration(seconds: 15),
      );
      _channel = channel;
      await channel.ready;
      _wsSub = channel.stream.listen(
        _onMessage,
        onError: _onSocketError,
        onDone: _onSocketDone,
        cancelOnError: false,
      );
      // Диагностика: полный JSON setup-сообщения в лог. Ключ в setup
      // не входит (передаётся только в URL), поэтому печатаем как есть.
      final setupJson = jsonEncode(_setupMessage());
      debugPrint('GeminiLiveProvider: setup -> $setupJson');
      channel.sink.add(setupJson);
      await setup.future.timeout(_connectTimeout);
      debugPrint('GeminiLiveProvider: сессия открыта');
    } on TimeoutException {
      await disconnect();
      rethrow;
    } catch (e) {
      await disconnect();
      throw GeminiLiveException(_describe(e));
    }
  }

  /// Разворачивает обёртки (WebSocketChannelException и т.п.), оставляя
  /// точный текст ошибки от сервера, и убирает API-ключ из текста.
  String _describe(Object error) {
    final text = error.toString();
    if (error is GeminiLiveException) return _sanitize(text);
    var msg = text;
    final idx = msg.indexOf('WebSocketChannelException');
    if (idx >= 0) {
      final colon = msg.indexOf(':', idx);
      if (colon >= 0 && colon + 1 < msg.length) {
        msg = msg.substring(colon + 1).trim();
      }
    }
    return _sanitize(msg);
  }

  /// Имя модели для setup: пустая строка из настроек заменяется дефолтом,
  /// префикс 'models/' добавляется, если пользователь его не указал.
  static String _resolveModelName(String? raw) {
    var m = (raw ?? '').trim();
    if (m.isEmpty) m = defaultModelName;
    m = m.replaceFirst(RegExp(r'^models/', caseSensitive: false), '');
    return 'models/$m';
  }

  /// Setup-сообщение собирается динамически в зависимости от модели:
  ///  - имя содержит 'extended-thinking' -> generationConfig дополняется
  ///    полем thinkingConfig {thinkingLevel: HIGH}, лишние поля
  ///    (proactive_audio и т.п.) не добавляются;
  ///  - имя содержит '3.8-live' (без extended) -> в generationConfig
  ///    остаётся ТОЛЬКО responseModalities: [AUDIO], никаких полей thinking.
  Map<String, dynamic> _setupMessage() {
    final generationConfig = <String, dynamic>{
      'responseModalities': <String>['AUDIO'],
    };
    if (_modelName.contains('extended-thinking')) {
      generationConfig['thinkingConfig'] = <String, String>{
        'thinkingLevel': 'HIGH',
      };
    }
    // Модели 3.8 не понимают outputAudioTranscription — не отправляем
    // это поле, чтобы сервер не отвечал ошибкой INVALID_ARGUMENT.
    final supportsTranscription = !_modelName.contains('3.8');
    // Модели 3.8-live (без extended-thinking): включаем серверную
    // авто-детекцию активности речи с пониженной чувствительностью на
    // границах речи. Никаких полей thinking для таких моделей не добавляем.
    final isLive38 =
        _modelName.contains('gemini-3.8-live') &&
        !_modelName.contains('extended');
    return <String, dynamic>{
      'setup': <String, dynamic>{
        'model': _modelName,
        'generationConfig': generationConfig,
        if (supportsTranscription)
          'outputAudioTranscription': const <String, dynamic>{},
        if (isLive38)
          'realtimeInputConfig': const <String, dynamic>{
            'automaticActivityDetection': <String, dynamic>{
              'startOfSpeechSensitivity': 'START_SENSITIVITY_LOW',
              'endOfSpeechSensitivity': 'END_SENSITIVITY_LOW',
              'prefixPaddingMs': 100,
              'silenceDurationMs': 500,
            },
          },
      },
    };
  }

  @override
  Future<void> sendAudio(List<int> pcmBytes) async {
    final channel = _channel;
    if (channel == null || !_connected || pcmBytes.isEmpty) return;
    final Uint8List bytes =
        pcmBytes is Uint8List ? pcmBytes : Uint8List.fromList(pcmBytes);
    final now = DateTime.now();
    if (_rms(bytes) >= _silenceRms) {
      _lastVoiceAt = now;
      _streamEndSent = false;
    }
    try {
      // Модели 3.8 принимают аудио через realtimeInput.audio, модели 2.5 —
      // через прежний формат realtimeInput.mediaChunks.
      final String payload;
      if (_modelName.contains('3.8')) {
        payload = jsonEncode(<String, dynamic>{
          'realtimeInput': <String, dynamic>{
            'audio': <String, String>{
              'mimeType': 'audio/pcm;rate=16000',
              'data': base64Encode(bytes),
            },
          },
        });
      } else {
        payload = jsonEncode(<String, dynamic>{
          'realtimeInput': <String, dynamic>{
            'mediaChunks': <Map<String, String>>[
              <String, String>{
                'mimeType': 'audio/pcm;rate=16000',
                'data': base64Encode(bytes),
              },
            ],
          },
        });
      }
      channel.sink.add(payload);
    } catch (e) {
      debugPrint('GeminiLiveProvider: ошибка отправки аудио: $e');
      return;
    }
    if (!_streamEndSent &&
        now.difference(_lastVoiceAt) >= _silenceForStreamEnd) {
      await sendAudioStreamEnd();
    }
  }

  /// Сообщает модели, что пользователь закончил говорить (audioStreamEnd).
  /// Повторная отправка до следующего громкого фрагмента не выполняется.
  Future<void> sendAudioStreamEnd() async {
    final channel = _channel;
    if (channel == null || !_connected || _streamEndSent) return;
    _streamEndSent = true;
    try {
      channel.sink.add(jsonEncode(<String, dynamic>{
        'realtimeInput': <String, dynamic>{'audioStreamEnd': true},
      }));
    } catch (e) {
      debugPrint('GeminiLiveProvider: ошибка audioStreamEnd: $e');
    }
  }

  /// Пользователь перебил модель: сообщаем серверу о завершении текущего
  /// хода (clientContent.turnComplete), чтобы модель остановила генерацию.
  Future<void> interrupt() async {
    final channel = _channel;
    if (channel == null || !_connected) return;
    try {
      channel.sink.add(jsonEncode(<String, dynamic>{
        'clientContent': <String, dynamic>{'turnComplete': true},
      }));
    } catch (e) {
      debugPrint('GeminiLiveProvider: ошибка отправки interrupt: $e');
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    final sub = _wsSub;
    _wsSub = null;
    try {
      await sub?.cancel();
    } catch (_) {}
    final setup = _setupCompleter;
    _setupCompleter = null;
    if (setup != null && !setup.isCompleted) {
      setup.completeError(StateError('Сессия закрыта'));
    }
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      try {
        await channel.sink.close();
      } catch (_) {}
    }
  }

  // ---------- приём ----------

  void _onMessage(dynamic raw) {
    final String text;
    if (raw is String) {
      text = raw;
    } else if (raw is List<int>) {
      text = utf8.decode(raw, allowMalformed: true);
    } else {
      return;
    }
    if (text.isEmpty) return;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final msg = Map<String, dynamic>.from(decoded);

    if (msg.containsKey('setupComplete')) {
      _connected = true;
      final c = _setupCompleter;
      _setupCompleter = null;
      if (c != null && !c.isCompleted) c.complete();
      onState?.call('listening');
      statusNotifier.value = 'listening';
      return;
    }

    if (msg['error'] != null) {
      lastError = _sanitize(_serverErrorText(msg['error']));
      debugPrint('GeminiLiveProvider: ошибка сервера: $lastError');
      final c = _setupCompleter;
      _setupCompleter = null;
      if (c != null && !c.isCompleted) {
        c.completeError(GeminiLiveException(lastError));
        return;
      }
      onState?.call('error');
      return;
    }

    final sc = msg['serverContent'];
    if (sc is! Map) return;
    if (sc['interrupted'] == true) {
      // Модель прервана (пользователь заговорил): сигнал в UI,
      // чтобы плеер немедленно остановился и не звучал поверх речи.
      if (!_interruptController.isClosed) {
        _interruptController.add(null);
      }
    }
    final turn = sc['modelTurn'];
    if (turn is Map && turn['parts'] is List) {
      for (final part in (turn['parts'] as List)) {
        if (part is! Map) continue;
        final inline = part['inlineData'];
        if (inline is! Map) continue;
        final data = inline['data'];
        if (data is! String || data.isEmpty) continue;
        // Первый аудио-фрагмент хода: сообщаем UI, что модель говорит.
        if (statusNotifier.value != 'speaking') {
          statusNotifier.value = 'speaking';
        }
        try {
          final pcm = base64Decode(data);
          if (pcm.isNotEmpty && !_audioController.isClosed) {
            _audioController.add(pcm);
          }
        } catch (e) {
          debugPrint('GeminiLiveProvider: битый аудиофрагмент: $e');
        }
      }
    }
    if (sc['turnComplete'] == true) {
      onState?.call('listening');
      statusNotifier.value = 'listening';
    }
  }

  void _onSocketError(Object error) {
    // Полный текст ошибки от сервера (без ключа) — в лог и в UI
    // (через lastError + onState, которые читает LiveScreen).
    lastError = _describe(error);
    debugPrint('GeminiLiveProvider: ошибка WebSocket: $lastError');
    _failOrState('error');
  }

  void _onSocketDone() {
    final channel = _channel;
    final code = channel?.closeCode;
    // 1006 (обрыв по таймауту) для extended-thinking: модель долго думала,
    // и соединение было закрыто — отдаём понятный текст в UI.
    if (code == 1006 && _modelName.contains('extended-thinking')) {
      lastError =
          'Модель долго думает, соединение прервано. Попробуйте еще раз';
      debugPrint('GeminiLiveProvider: соединение закрыто: $lastError');
      _failOrState('closed');
      return;
    }
    final reason = (channel?.closeReason ?? '').trim();
    // Полный текст, который прислал сервер при закрытии, показываем в UI.
    final details = StringBuffer('Сервер закрыл соединение');
    if (code != null) details.write(' (код $code');
    if (reason.isNotEmpty) {
      if (code != null) {
        details.write(', причина: $reason');
      } else {
        details.write(' (причина: $reason');
      }
    }
    if (code != null || reason.isNotEmpty) details.write(')');
    lastError = _sanitize(details.toString());
    debugPrint('GeminiLiveProvider: соединение закрыто: $lastError');
    _failOrState('closed');
  }

  void _failOrState(String state) {
    final c = _setupCompleter;
    _setupCompleter = null;
    if (c != null && !c.isCompleted) {
      c.completeError(GeminiLiveException(lastError));
      return;
    }
    if (_connected) {
      _connected = false;
      onState?.call(state);
    }
  }

  // ---------- утилиты ----------

  /// Точный текст ошибки сервера: из объекта ошибки берём поле message,
  /// если оно есть (формат {"error": {"code": ..., "message": ...}}).
  String _serverErrorText(Object error) {
    if (error is Map) {
      final m = error['message'];
      if (m is String && m.trim().isNotEmpty) return m;
      return error.toString();
    }
    return error.toString();
  }

  /// Убирает API-ключ из текстов ошибок, чтобы он не попадал в интерфейс.
  String _sanitize(Object error) {
    final text = error.toString();
    if (_apiKey.isEmpty) return text;
    return text.replaceAll(_apiKey, '***');
  }

  /// RMS-уровень PCM16 little-endian, нормирован к диапазону 0..1.
  static double _rms(Uint8List bytes) {
    final n = bytes.lengthInBytes ~/ 2;
    if (n == 0) return 0;
    final view = ByteData.sublistView(bytes);
    double sum = 0;
    for (int i = 0; i < n; i++) {
      final s = view.getInt16(i * 2, Endian.little) / 32768.0;
      sum += s * s;
    }
    return math.sqrt(sum / n);
  }
}
