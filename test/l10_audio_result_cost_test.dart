// Тесты L10-audio-result-cost: аудиокарточка вместо видеоплеера,
// стоимость TTS (документированное total_cost по X-Generation-Id),
// независимая доставка аудио при сбое GET стоимости, идемпотентное
// позднее обновление стоимости, совместимость со старым VideoPart-аудио
// и действия карточки (play/save/share тем же файлом без новой генерации).
//
// L10-audio-result-cost-heal2: при инициализированном
// TestWidgetsFlutterBinding (нужен для testWidgets-частей этого файла)
// flutter_test ставит глобальный HttpOverrides-заглушку, и КАЖДЫЙ
// HttpClient (package:http) получает 400 без обращения к сети. Поэтому
// четыре серверных теста (L10-AUDIO-T-POST, L10-AUDIO-T-COST,
// L10-AUDIO-T-COST-LATE, L10-AUDIO-T-NOCOST) не достучались до
// локального _AudioCostServer: POST не приходил (postIdx == -1) и
// GenCompleted не появлялся. Фикс — как в зелёных i1/f1-тестах:
// сетевые вызовы выполняются в зоне HttpOverrides.runWithHttpOverrides
// с _RealHttpOverrides (базовая реализация dart:io). Продакшен не тронут.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/app_state.dart' show settings;
import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/audio_cost_update.dart';
import '../lib/core/generation/audio_executors.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/message_part.dart';
import '../lib/models/chat_message.dart';
import '../lib/widgets/audio_result_card.dart';
import '../lib/widgets/message_view.dart';
import '../lib/widgets/video_player_card.dart';

/// Сервер-двойник RouterAI: POST /api/v1/audio/speech отдаёт сырые байты
/// и X-Generation-Id; GET /api/v1/generation?id=... — JSON с total_cost
/// (или ошибку/задержку — по настройке теста).
class _AudioCostServer {
  _AudioCostServer._(this._server);

  final HttpServer _server;
  final List<String> methods = <String>[];
  final List<String> paths = <String>[];
  final List<String> rawQueries = <String>[];
  final List<Map<String, String>> queryParameters =
      <Map<String, String>>[];
  final List<Map<String, dynamic>> bodies = <Map<String, dynamic>>[];
  final List<String> authHeaders = <String>[];

  int speechStatus = 200;
  int generationStatus = 200;
  Duration generationDelay = Duration.zero;
  bool includeGenerationHeader = true;
  String generationId = 'g-1';
  String costJson = '{"total_cost": 0.86105448}';
  String errorJson = '{"error":{"message":"internal error"}}';
  List<int> payload = <int>[0xFF, 0xFB, 0x90, 0x00, 7, 8, 9, 10];

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_AudioCostServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final srv = _AudioCostServer._(server);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      srv.methods.add(req.method);
      srv.paths.add(req.uri.path);
      srv.rawQueries.add(req.uri.query);
      srv.queryParameters.add(Map<String, String>.of(req.uri.queryParameters));
      srv.authHeaders.add(req.headers.value('authorization') ?? '');
      Map<String, dynamic> parsed = <String, dynamic>{};
      if (body.trim().isNotEmpty) {
        try {
          final j = jsonDecode(body);
          if (j is Map) parsed = Map<String, dynamic>.from(j);
        } catch (_) {}
      }
      srv.bodies.add(parsed);

      final rsp = req.response;
      if (req.uri.path.endsWith('/generation')) {
        if (srv.generationDelay > Duration.zero) {
          await Future<void>.delayed(srv.generationDelay);
        }
        rsp.statusCode = srv.generationStatus;
        rsp.headers.contentType = ContentType.json;
        rsp.write(
          srv.generationStatus == 200 ? srv.costJson : srv.errorJson,
        );
      } else if (req.uri.path.endsWith('/audio/speech')) {
        if (srv.speechStatus == 200) {
          rsp.statusCode = 200;
          if (srv.includeGenerationHeader &&
              srv.generationId.trim().isNotEmpty) {
            rsp.headers.set('x-generation-id', srv.generationId);
          }
          rsp.headers.contentType = ContentType.parse('audio/mpeg');
          rsp.add(srv.payload);
        } else {
          rsp.statusCode = srv.speechStatus;
          rsp.headers.contentType = ContentType.json;
          rsp.write(srv.errorJson);
        }
      } else {
        rsp.statusCode = 404;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.errorJson);
      }
      await rsp.close();
    });
    return srv;
  }

  Future<void> close() => _server.close(force: true);
}

class _ConnectionCounter extends HttpOverrides {
  int connections = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    connections++;
    return super.createHttpClient(context);
  }
}

/// L10-audio-result-cost-heal2: настоящий HttpClient для локального
/// HttpServer внутри теста при инициализированном TestWidgetsFlutterBinding
/// (тот же приём, что _RealHttpOverrides в i1/f1-тестах).
class _RealHttpOverrides extends HttpOverrides {}

class _FakeAudioPlayback implements AudioPlayback {
  final ValueNotifier<AudioPlaybackState> _state =
      ValueNotifier<AudioPlaybackState>(const AudioPlaybackState());

  int initializeCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  int seekCalls = 0;
  bool disposed = false;

  @override
  ValueListenable<AudioPlaybackState> get state => _state;

  @override
  Future<void> initialize() async {
    initializeCalls++;
    _state.value = const AudioPlaybackState(
      initialized: true,
      duration: Duration(seconds: 12),
      position: Duration.zero,
    );
  }

  @override
  Future<void> play() async {
    playCalls++;
    _state.value = _state.value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _state.value = _state.value.copyWith(isPlaying: false);
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls++;
    _state.value = _state.value.copyWith(position: position, isCompleted: false);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _state.dispose();
  }
}

Future<List<GenerationEvent>> _runTts(
  _AudioCostServer server, {
  String apiKey = 'secret-key',
  String input = 'Привет, мир!',
}) {
  final request = GenerationRequest(
    baseUrl: '${server.base}/api/v1',
    apiKey: apiKey,
    model: 'x-ai/grok-voice-tts-1.0',
    messages: <Map<String, dynamic>>[
      <String, dynamic>{'role': 'user', 'content': input},
    ],
    stream: false,
    parameters: <String, dynamic>{
      'voice': 'eve',
      'response_format': 'mp3',
    },
    routeHint: ModelTypes.tts,
  );
  // L10-audio-result-cost-heal2: HTTP-вызовы исполнителя идут в зоне
  // настоящего HttpClient — иначе глобальная заглушка flutter_test
  // отвечает 400 и локальный сервер не получает ни одного запроса.
  return HttpOverrides.runWithHttpOverrides<Future<List<GenerationEvent>>>(
    () => GenerationService().generate(request).toList(),
    _RealHttpOverrides(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    AudioSelectionStore.reset();
    AudioSpeechExecutor.costGrace =
        const Duration(milliseconds: 800);
    AudioSpeechExecutor.costLateWait =
        const Duration(seconds: 5);
    // L12-routerai-tts-cost: повторы стоимости в тестах — миллисекунды.
    AudioSpeechExecutor.costRetryDelays = const <Duration>[
      Duration(milliseconds: 1),
      Duration(milliseconds: 1),
    ];
    audioPlaybackFactoryOverride = null;
    tempDir = await Directory.systemTemp.createTemp('l10_audio_');
    ArtifactMaterializer.documentsDirOverride = tempDir.path;
  });

  tearDown(() async {
    AudioSelectionStore.reset();
    AudioSpeechExecutor.costGrace =
        const Duration(milliseconds: 800);
    AudioSpeechExecutor.costLateWait =
        const Duration(seconds: 5);
    AudioSpeechExecutor.costRetryDelays = const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
    ];
    audioPlaybackFactoryOverride = null;
    ArtifactMaterializer.documentsDirOverride = null;
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('L10-AUDIO-T-POST: POST /audio/speech несёт model/input/voice/'
      'response_format и Bearer; GET стоимости — тот же Bearer и '
      'корректно закодированный id', () async {
    final server = await _AudioCostServer.start();
    addTearDown(server.close);
    // Спецсимволы в X-Generation-Id: query обязан кодироваться, а не
    // склеиваться в сырой URL.
    server
      ..generationId = 'g-1/special+&'
      ..costJson = '{"total_cost": 0.42}';

    final events = await _runTts(server);

    final postIdx = server.methods.indexOf('POST');
    expect(postIdx, greaterThanOrEqualTo(0));
    expect(server.paths[postIdx], '/api/v1/audio/speech');
    final body = server.bodies[postIdx];
    expect(body['model'], 'x-ai/grok-voice-tts-1.0');
    expect(body['input'], 'Привет, мир!');
    expect(body['voice'], 'eve');
    expect(body['response_format'], 'mp3');
    expect(server.authHeaders[postIdx], 'Bearer secret-key');

    final getIdx = server.methods.indexOf('GET');
    expect(getIdx, greaterThan(postIdx));
    expect(server.paths[getIdx], '/api/v1/generation');
    expect(server.authHeaders[getIdx], 'Bearer secret-key');
    expect(
      server.queryParameters[getIdx]['id'],
      'g-1/special+&',
    );
    // Сырой query не содержит незакодированных разделителей значения.
    expect(server.rawQueries[getIdx], isNot(contains('id=g-1/special+&')));

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    final c = completed.single;
    expect(c.kind, 'audio');
    expect(c.localPath, endsWith('.mp3'));
    expect(await File(c.localPath).readAsBytes(), server.payload);
  });

  test('L10-AUDIO-T-COST: GET вернул 0.86105448 RUB — стоимость в '
      'MessageCost (RUB), итог прибавлен ровно один раз', () async {
    final server = await _AudioCostServer.start();
    addTearDown(server.close);
    server
      ..generationId = 'g-1'
      ..costJson = '{"total_cost": 0.86105448}';

    final events = await _runTts(server);
    final completed = events.whereType<GenCompleted>().single;
    final late = events.whereType<GenCostUpdated>().toList();
    final cost = completed.cost ?? (late.isEmpty ? null : late.first.cost);
    expect(cost, isNotNull);
    expect(cost!.cost, closeTo(0.86105448, 1e-9));
    expect(cost.currency, 'RUB');

    // Применение к AudioPart + идемпотентный повтор: итог чата растёт
    // ровно один раз (второй вызов ничего не меняет).
    final reply = ChatMessage(
      id: 'a1',
      role: 'assistant',
      parts: <MessagePart>[
        AudioPart.fromPath(
          completed.localPath,
          generationId: completed.jobId,
        ),
      ],
    );
    var chatTotal = 0.0;
    final first = applyAudioCostToMessage(
      reply,
      cost,
      generationId: completed.jobId,
    );
    expect(first.changed, isTrue);
    chatTotal += first.addedRub;
    expect(chatTotal, closeTo(0.86105448, 1e-9));
    final part = reply.parts.single as AudioPart;
    expect(part.cost, isNotNull);
    expect(part.cost!.cost, closeTo(0.86105448, 1e-9));
    expect(part.cost!.currency, 'RUB');

    final second = applyAudioCostToMessage(
      reply,
      cost,
      generationId: completed.jobId,
    );
    expect(second.changed, isFalse);
    expect(second.addedRub, 0);
    chatTotal += second.addedRub;
    expect(chatTotal, closeTo(0.86105448, 1e-9));
    expect((reply.parts.single as AudioPart).cost, same(part.cost));
  });

  testWidgets(
      'L10-AUDIO-T-COST-UI: аудиокарточка без VideoPlayerCard',
      (tester) async {
    audioPlaybackFactoryOverride =
        (String source, {required bool isLocal}) => _FakeAudioPlayback();
    final reply = ChatMessage(
      id: 'a1-ui',
      role: 'assistant',
      parts: <MessagePart>[
        AudioPart.fromUrl(
          'https://cdn.example/l10-audio.mp3',
          generationId: 'g-1',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: reply),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(AudioResultCard), findsOneWidget);
    expect(find.byType(VideoPlayerCard), findsNothing);
  });

  test('L10-AUDIO-T-COST-LATE: медленный GET — аудио доставлено сразу '
      'с cost == null, поздний GenCostUpdated применяется идемпотентно',
      () async {
    final server = await _AudioCostServer.start();
    addTearDown(server.close);
    server
      ..generationId = 'g-late'
      ..generationDelay = const Duration(milliseconds: 180)
      ..costJson = '{"total_cost": 0.33}';
    AudioSpeechExecutor.costGrace = const Duration(milliseconds: 25);

    final events = await _runTts(server);
    final completed = events.whereType<GenCompleted>().single;
    expect(completed.kind, 'audio');
    expect(completed.cost, isNull);
    expect(File(completed.localPath).existsSync(), isTrue);

    final updated = events.whereType<GenCostUpdated>().single;
    expect(updated.jobId, 'g-late');
    expect(updated.cost.cost, closeTo(0.33, 1e-9));
    expect(updated.cost.currency, 'RUB');

    final reply = ChatMessage(
      id: 'late',
      role: 'assistant',
      parts: <MessagePart>[
        AudioPart.fromPath(
          completed.localPath,
          generationId: completed.jobId,
        ),
      ],
    );
    final r1 = applyAudioCostToMessage(reply, updated.cost,
        generationId: updated.jobId);
    expect(r1.changed, isTrue);
    expect(r1.addedRub, closeTo(0.33, 1e-9));
    final r2 = applyAudioCostToMessage(reply, updated.cost,
        generationId: updated.jobId);
    expect(r2.changed, isFalse);
    expect(r2.addedRub, 0);
  });

  test('L10-AUDIO-T-NOCOST: GET 500 или отсутствие ID — аудио доступно, '
      'стоимость неизвестна (не ноль), повтор GET не делает новый POST',
      () async {
    // --- GET 500 ---
    final server = await _AudioCostServer.start();
    addTearDown(server.close);
    server
      ..generationId = 'g-500'
      ..generationStatus = 500;

    final events = await _runTts(server);
    final completed = events.whereType<GenCompleted>().single;
    expect(completed.kind, 'audio');
    expect(completed.cost, isNull);
    expect(events.whereType<GenCostUpdated>(), isEmpty);
    expect(File(completed.localPath).existsSync(), isTrue);
    expect(
      server.methods.where((m) => m == 'POST').length,
      1,
    );
    final getCountBefore = server.methods.where((m) => m == 'GET').length;
    // L12-routerai-tts-cost: GET 500 повторяется (1 + 2 повтора из
    // тестовых пауз), стоимость после исчерпания — неизвестна.
    expect(getCountBefore, 3);

    // Повтор запроса стоимости — только GET, без нового POST.
    server
      ..generationStatus = 200
      ..costJson = '{"total_cost": 0.27}';
    // L10-audio-result-cost-heal2: прямой HTTP-вызов тоже в зоне
    // настоящего HttpClient (глобальная заглушка flutter_test даёт 400).
    final retried = await HttpOverrides.runWithHttpOverrides<
        Future<MessageCost?>>(
      () => AudioSpeechExecutor.fetchGenerationCost(
        baseUrl: '${server.base}/api/v1',
        apiKey: 'secret-key',
        generationId: 'g-500',
      ),
      _RealHttpOverrides(),
    );
    expect(retried, isNotNull);
    expect(retried!.cost, closeTo(0.27, 1e-9));
    expect(retried.currency, 'RUB');
    expect(
      server.methods.where((m) => m == 'POST').length,
      1,
      reason: 'повтор стоимости не создаёт новую генерацию (POST)',
    );
    expect(
      server.methods.where((m) => m == 'GET').length,
      getCountBefore + 1,
    );

    // --- ID отсутствует ---
    final serverNoId = await _AudioCostServer.start();
    addTearDown(serverNoId.close);
    serverNoId.includeGenerationHeader = false;

    final noIdEvents = await _runTts(serverNoId);
    final noIdCompleted =
        noIdEvents.whereType<GenCompleted>().single;
    expect(noIdCompleted.kind, 'audio');
    expect(noIdCompleted.cost, isNull);
    expect(noIdEvents.whereType<GenCostUpdated>(), isEmpty);
    expect(File(noIdCompleted.localPath).existsSync(), isTrue);
    expect(serverNoId.methods, contains('POST'));
    expect(serverNoId.methods, isNot(contains('GET')));
    expect(
      serverNoId.methods.where((m) => m == 'POST').length,
      1,
    );
  });

  test('L10-AUDIO-T-LEGACY: старый VideoPart с достоверным аудиофайлом '
      'читается как аудио (путь/стоимость сохранены), обычный MP4 '
      'остаётся видео', () async {
    final audioDir = Directory('${tempDir.path}/GenTech/audio');
    await audioDir.create(recursive: true);
    final audioFile = File('${audioDir.path}/audio_1.mp3');
    await audioFile.writeAsBytes(<int>[0xFF, 0xFB, 1, 2, 3]);

    final videoDir = Directory('${tempDir.path}/GenTech/videos');
    await videoDir.create(recursive: true);
    final videoFile = File('${videoDir.path}/vid_1.mp4');
    await videoFile.writeAsBytes(<int>[0, 0, 0, 0, 0x66, 0x74, 0x79, 0x70]);

    final oldAudio = ChatMessage.fromJson(<String, dynamic>{
      'id': 'm-old-audio',
      'role': 'assistant',
      'parts': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'video',
          'localPath': audioFile.path,
          'remoteUrl': null,
          'cost': <String, dynamic>{
            'cost': 0.86105448,
            'currency': 'RUB',
          },
        },
      ],
    });
    expect(oldAudio.parts.single, isA<AudioPart>());
    final ap = oldAudio.parts.single as AudioPart;
    expect(ap.localPath, audioFile.path);
    expect(ap.cost, isNotNull);
    expect(ap.cost!.cost, closeTo(0.86105448, 1e-9));
    expect(ap.cost!.currency, 'RUB');

    final roundTrip = ChatMessage.fromJson(oldAudio.toJson());
    expect(roundTrip.parts.single, isA<AudioPart>());
    final ap2 = roundTrip.parts.single as AudioPart;
    expect(ap2.localPath, audioFile.path);
    expect(ap2.cost!.cost, closeTo(0.86105448, 1e-9));
    expect(ap2.cost!.currency, 'RUB');

    final oldVideo = ChatMessage.fromJson(<String, dynamic>{
      'id': 'm-old-video',
      'role': 'assistant',
      'parts': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'video',
          'localPath': videoFile.path,
          'remoteUrl': 'https://cdn.example/clip.mp4',
          'cost': <String, dynamic>{
            'cost': 2.5,
            'currency': 'RUB',
          },
        },
      ],
    });
    expect(oldVideo.parts.single, isA<VideoPart>());
    expect(oldVideo.parts.single, isNot(isA<AudioPart>()));
    final vp = oldVideo.parts.single as VideoPart;
    expect(vp.localPath, videoFile.path);
    expect(vp.cost!.cost, closeTo(2.5, 1e-9));

    final videoRoundTrip = ChatMessage.fromJson(oldVideo.toJson());
    expect(videoRoundTrip.parts.single, isA<VideoPart>());
    expect(videoRoundTrip.parts.single, isNot(isA<AudioPart>()));
    expect(
      (videoRoundTrip.parts.single as VideoPart).cost!.cost,
      closeTo(2.5, 1e-9),
    );

    // URL/data-формы аудио тоже распознаются только по надёжным
    // признакам (аудио-расширение / data:audio).
    final audioUrlMsg = ChatMessage(
      id: 'm-url-audio',
      role: 'assistant',
      parts: <MessagePart>[
        AudioPart.fromUrl(
          'https://cdn.example/voice/final.mp3',
          cost: const MessageCost(cost: 0.5, currency: 'RUB'),
          generationId: 'g-url',
        ),
      ],
    );
    final decodedUrl =
        ChatMessage.fromJson(audioUrlMsg.toJson()).parts.single;
    expect(decodedUrl, isA<AudioPart>());
    expect((decodedUrl as AudioPart).remoteUrl,
        'https://cdn.example/voice/final.mp3');
    expect(decodedUrl.cost!.cost, closeTo(0.5, 1e-9));
    expect(decodedUrl.generationId, 'g-url');
  });

  testWidgets(
      'L10-AUDIO-T-LEGACY-UI: старый VideoPart-аудио рисуется '
      'аудиокарточкой, не видеоплеером', (tester) async {
    audioPlaybackFactoryOverride =
        (String source, {required bool isLocal}) => _FakeAudioPlayback();
    const legacyPath = '/tmp/l10_legacy_audio/audio_1.mp3';
    final legacy = ChatMessage.fromJson(<String, dynamic>{
      'id': 'm-old-audio-ui',
      'role': 'assistant',
      'parts': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'video',
          'localPath': legacyPath,
          'remoteUrl': null,
          'cost': <String, dynamic>{
            'cost': 0.86105448,
            'currency': 'RUB',
          },
        },
      ],
    });
    expect(legacy.parts.single, isA<AudioPart>());

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: legacy),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    final card = tester.widget<AudioResultCard>(
      find.byType(AudioResultCard),
    );
    expect(card.part.localPath, legacyPath);
    expect(card.part.cost!.cost, closeTo(0.86105448, 1e-9));
    expect(find.byType(VideoPlayerCard), findsNothing);
  });

  testWidgets('L10-AUDIO-T-ACTIONS: duration из плеера; play/pause, '
      'сохранить и поделиться получают тот же файл без новой генерации',
      (tester) async {
    final file = File('${tempDir.path}/reply.mp3');
    // testWidgets исполняется в fake-async зоне: реальный ввод-вывод
    // (запись файла) выполняем в tester.runAsync, иначе await не
    // завершается (см. шапку l10_friendly_errors_test.dart).
    await tester.runAsync(
      () => file.writeAsBytes(<int>[0xFF, 0xFB, 5, 6, 7, 8]),
    );

    final counter = _ConnectionCounter();
    HttpOverrides.global = counter;
    addTearDown(() => HttpOverrides.global = null);

    final fake = _FakeAudioPlayback();
    final saved = <String>[];
    final shared = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AudioResultCard(
              part: AudioPart.fromPath(file.path),
              palette: settings.palette,
              playback: fake,
              onSave: (source) async => saved.add(source),
              onShare: (source) async => shared.add(source),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    // Длительность взята из плеера: 12 секунд -> 00:12.
    expect(fake.initializeCalls, 1);
    expect(find.textContaining('00:12'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('audio_play_pause')));
    await tester.pump();
    expect(fake.playCalls, 1);

    await tester.tap(find.byKey(const ValueKey('audio_play_pause')));
    await tester.pump();
    expect(fake.pauseCalls, 1);

    await tester.tap(find.byKey(const ValueKey('audio_save')));
    await tester.pumpAndSettle();
    expect(saved, <String>[file.path]);

    await tester.tap(find.byKey(const ValueKey('audio_share')));
    await tester.pumpAndSettle();
    expect(shared, <String>[file.path]);

    // Действия работают с тем же локальным файлом и не создают новую
    // генерацию/сетевые запросы.
    expect(counter.connections, 0);
    expect(file.existsSync(), isTrue);

    // Недоступный файл обрабатывается заглушкой без видеополотна.
    final missing = File('${tempDir.path}/missing.mp3');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioResultCard(
            part: AudioPart.fromPath(missing.path),
            palette: settings.palette,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(AudioResultCard), findsOneWidget);
    expect(find.byType(VideoPlayerCard), findsNothing);
    expect(find.text('Аудио недоступно'), findsOneWidget);
  });
}
