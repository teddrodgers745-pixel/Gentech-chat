// L12-routerai-tts-cost: стоимость озвучки RouterAI добирается
// повторными GET /generation?id= (total_cost), а не одним запросом.
//
// Живой тест #928: «стоимость неизвестна» у Gemini/AssemblyAI TTS.
// Причина: единственный GET сразу после POST возвращался быстро с ещё
// не посчитанной стоимостью (total_cost null/0), исполнитель считал
// это финалом. Оценка по символам для RouterAI не выдумывается — в
// его каталоге tts_per_million_characters нет.
//
// Приёмка:
//  - стоимость приходит с третьей попытки (null, 0, сумма) — показана
//    (GenCompleted сразу или GenCostUpdated вдогонку), POST один;
//  - стоимость никогда не приходит — после окна повторов честно
//    неизвестна (cost == null, не ноль), аудио доступно, POST один.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/audio_executors.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;

class _RealHttpOverrides extends HttpOverrides {}

class _CostServer {
  _CostServer._(this._server);
  final HttpServer _server;
  final List<String> methods = <String>[];

  /// Ответы GET /generation по очереди; последний повторяется.
  List<String> costResponses = <String>['{"total_cost": null}'];
  int _costIdx = 0;

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  int get postCount => methods.where((m) => m == 'POST').length;
  int get getCount => methods.where((m) => m == 'GET').length;

  static Future<_CostServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final srv = _CostServer._(server);
    server.listen((req) async {
      await utf8.decoder.bind(req).join();
      srv.methods.add(req.method);
      final rsp = req.response;
      if (req.uri.path.endsWith('/generation')) {
        final idx = srv._costIdx < srv.costResponses.length
            ? srv._costIdx
            : srv.costResponses.length - 1;
        srv._costIdx++;
        rsp.statusCode = 200;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.costResponses[idx]);
      } else {
        rsp.statusCode = 200;
        rsp.headers.set('x-generation-id', 'g-cost-1');
        rsp.headers.contentType = ContentType.parse('audio/mpeg');
        rsp.add(<int>[0xFF, 0xFB, 0x90, 0x00, 1, 2, 3]);
      }
      await rsp.close();
    });
    return srv;
  }

  Future<void> close() => _server.close(force: true);
}

Future<List<GenerationEvent>> _runTts(_CostServer server) {
  final request = GenerationRequest(
    baseUrl: '${server.base}/api/v1',
    apiKey: 'secret-key',
    model: 'google/gemini-tts',
    messages: <Map<String, dynamic>>[
      <String, dynamic>{'role': 'user', 'content': 'Привет!'},
    ],
    stream: false,
    parameters: <String, dynamic>{
      'voice': 'Charon',
      'response_format': 'mp3',
      'voice_contract': 'required',
    },
    routeHint: ModelTypes.tts,
  );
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
    AudioSpeechExecutor.costGrace = const Duration(milliseconds: 10);
    AudioSpeechExecutor.costRetryDelays = const <Duration>[
      Duration(milliseconds: 1),
      Duration(milliseconds: 1),
      Duration(milliseconds: 1),
    ];
    tempDir = await Directory.systemTemp.createTemp('l12_cost_');
    ArtifactMaterializer.documentsDirOverride = tempDir.path;
  });

  tearDown(() async {
    AudioSelectionStore.reset();
    AudioSpeechExecutor.costGrace = const Duration(milliseconds: 800);
    AudioSpeechExecutor.costRetryDelays = const <Duration>[
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
    ];
    ArtifactMaterializer.documentsDirOverride = null;
    try {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  test('L12-COST-T-RETRY: total_cost null, затем 0, затем сумма — '
      'стоимость показана, POST один', () async {
    final server = await _CostServer.start();
    addTearDown(server.close);
    server.costResponses = <String>[
      '{"total_cost": null}',
      '{"total_cost": 0}',
      '{"total_cost": 0.42}',
    ];

    final events = await _runTts(server);
    final completed = events.whereType<GenCompleted>().single;
    expect(completed.kind, 'audio');
    final late = events.whereType<GenCostUpdated>().toList();
    final cost = completed.cost ?? (late.isEmpty ? null : late.single.cost);
    expect(cost, isNotNull);
    expect(cost!.cost, closeTo(0.42, 1e-9));
    expect(cost.currency, 'RUB');
    expect(server.postCount, 1);
    expect(server.getCount, 3);
  });

  test('L12-COST-T-NEVER: стоимость не приходит — после повторов '
      'честно неизвестна, аудио доступно', () async {
    final server = await _CostServer.start();
    addTearDown(server.close);
    server.costResponses = <String>['{"total_cost": null}'];

    final events = await _runTts(server);
    final completed = events.whereType<GenCompleted>().single;
    expect(completed.kind, 'audio');
    expect(completed.cost, isNull);
    expect(events.whereType<GenCostUpdated>(), isEmpty);
    expect(File(completed.localPath).existsSync(), isTrue);
    expect(server.postCount, 1);
    // 1 первый GET + 3 повтора из тестовых пауз.
    expect(server.getCount, 4);
  });
}
