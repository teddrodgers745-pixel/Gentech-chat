// Тесты R-AUDIO-1: аудио-модели RouterAI — TTS /api/v1/audio/speech,
// STT /api/v1/audio/transcriptions, input_audio в чате — отдельно от
// локальной озвучки ответов (TtsService работает on-device и не
// выполняет сетевых запросов).
//
// Живой сервер-двойник: локальный HttpServer на 127.0.0.1 — тестируем
// ПОЛНЫЙ путь GenerationService -> AudioSpeechExecutor /
// AudioTranscriptionExecutor -> ArtifactMaterializer -> события.
//
// A2-1: POST /audio/speech, POST /audio/transcriptions и
// GET /generation?id= уходят с Authorization: Bearer <ключ>
// (request.apiKey, префикс 'Bearer ' снят); 401 маппится в AuthError.
//
// A2-6:
//  * голос обязателен для TTS без input_references (доки RouterAI),
//    поэтому TTS-тесты, проверяющие HTTP-доставку, явно выбирают голос;
//  * пустое тело 200 от TTS не превращается в беззвучный WAV/mp3;
//  * STT читает usage.cost и отдаёт фактическую цену в GenCompleted;
//  * два прикреплённых аудио распознаются оба (без молчаливого выброса).
//
// A2-1-heal1 (лог CI run 48376143953, шаг Run tests, единственное
// падение A2-1-T-STT-401 на 453:5 — «Expected: an object with length
// of <1> / Actual: []»): причина в САМОЙ фикстуре сервера, не в
// приложении. Ветка `/transcriptions` обработчика _AudioServer всегда
// отвечала 200 с transcriptionJson и не читала ни speechStatus, ни
// errorJson — тест STT-401 не мог воспроизвести 401 (speechStatus
// управляет ТОЛЬКО веткой /speech, а сам тест его и не ставил).
// Исполнитель получил 200, честно отдал GenerationDelta, и список
// GenerationFailure оказался пустым. Фикс фикстуры: отдельное поле
// transcriptionStatus (по умолчанию 200) — не-200 отдаёт errorJson,
// как и ветка /speech. Продакшен не менялся: AudioTranscriptionExecutor
// уже маппит 401 в AuthError через _AudioCommon.errorFor.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/gen_error.dart' show AuthError;
import '../lib/services/chat_service.dart';
import '../lib/services/tts_service.dart';

/// Сервер-двойник RouterAI: POST /api/v1/audio/speech возвращает СЫРЫЕ
/// байты аудио (+ X-Generation-Id), GET /api/v1/generation?id= возвращает
/// total_cost, POST /api/v1/audio/transcriptions — JSON text+usage.
/// A2-1: сервер записывает заголовок Authorization каждого запроса.
class _AudioServer {
  _AudioServer._(this._server);

  final HttpServer _server;
  final List<String> methods = <String>[];
  final List<String> paths = <String>[];
  final List<String> queries = <String>[];
  final List<String> bodies = <String>[];
  final List<String> authHeaders = <String>[];

  // Ответ на POST /audio/speech.
  int speechStatus = 200;
  // A2-1-heal1: статус ответа POST /audio/transcriptions — управляется
  // тестом отдельно (ветка /speech им не управляется). Не-200 отдаёт
  // errorJson (сценарий A2-1-T-STT-401: 401 -> AuthError).
  int transcriptionStatus = 200;
  List<int> payload = const <int>[];
  String contentType = 'audio/mpeg';
  Map<String, String> speechHeaders = const <String, String>{
    'x-generation-id': 'gen_777',
  };
  String errorJson = '{"error":{"message":"bad voice"}}';

  // Ответ на GET /generation (total_cost, в рублях).
  String costJson = '{"total_cost": 0.42}';

  // Ответ на POST /audio/transcriptions.
  String transcriptionJson =
      '{"text": "Привет, это тест.", '
      '"usage": {"seconds": 9.2, "cost": 0.19}}';

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_AudioServer> start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final srv = _AudioServer._(s);
    s.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      srv.methods.add(req.method);
      srv.paths.add(req.uri.path);
      srv.queries.add(req.uri.query);
      srv.bodies.add(body);
      srv.authHeaders.add(req.headers.value('authorization') ?? '');
      final rsp = req.response;
      if (req.uri.path.endsWith('/generation')) {
        rsp.statusCode = 200;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.costJson);
      } else if (req.uri.path.endsWith('/transcriptions')) {
        // A2-1-heal1: статус транскрипции управляется тестом —
        // не-200 отдаёт errorJson (сценарий 401 -> AuthError).
        rsp.statusCode = srv.transcriptionStatus;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.transcriptionStatus == 200
            ? srv.transcriptionJson
            : srv.errorJson);
      } else if (srv.speechStatus == 200) {
        rsp.statusCode = 200;
        srv.speechHeaders.forEach(rsp.headers.set);
        rsp.headers.contentType = ContentType.parse(srv.contentType);
        rsp.add(srv.payload);
      } else {
        rsp.statusCode = srv.speechStatus;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.errorJson);
      }
      await rsp.close();
    });
    return srv;
  }

  Future<void> close() => _server.close(force: true);
}

/// Счётчик любых попыток создать HTTP-соединение (HttpOverrides):
/// для T-LOCAL — доказательство, что локальная озвучка не выходит в сеть.
class _ConnectionCounter extends HttpOverrides {
  int connections = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    connections++;
    return super.createHttpClient(context);
  }
}

Map<String, dynamic> userMessage(
  String prompt, {
  String? audioData,
  String? audioFormat,
}) {
  if (audioData == null) {
    return <String, dynamic>{'role': 'user', 'content': prompt};
  }
  return <String, dynamic>{
    'role': 'user',
    'content': <Map<String, dynamic>>[
      <String, dynamic>{'type': 'text', 'text': prompt},
      <String, dynamic>{
        'type': 'input_audio',
        'input_audio': <String, dynamic>{
          'data': audioData,
          'format': audioFormat ?? 'wav',
        },
      },
    ],
  };
}

void main() {
  setUp(() {
    AudioSelectionStore.reset();
    ChatService.activeModelAcceptsAudioInput = false;
  });

  Future<String> tempDirFor(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    ArtifactMaterializer.documentsDirOverride = dir.path;
    return dir.path;
  }

  test('R-AUDIO-1-T-TTS: POST /api/v1/audio/speech, mp3 сохраняется в '
      'файл, стоимость подтягивается по X-Generation-Id', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    final temp = await tempDirFor('r_audio_tts');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => Directory(temp).delete(recursive: true));
    server
      ..payload = <int>[0xFF, 0xFB, 0x90, 0x00, 1, 2, 3, 4, 5]
      ..contentType = 'audio/mpeg'
      ..speechHeaders = <String, String>{'x-generation-id': 'gen_777'};

    // Выбор пользователя: голос eve (доки RouterAI, grok-voice-tts-1.0),
    // формат mp3.
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[userMessage('Привет, мир!')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // POST ушёл именно в /audio/speech с телом из доков RouterAI.
    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/speech');
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body['model'], 'x-ai/grok-voice-tts-1.0');
    expect(body['input'], 'Привет, мир!');
    expect(body['voice'], 'eve');
    expect(body['response_format'], 'mp3');
    expect(body.containsKey('input_references'), isFalse);

    // A2-1: POST /audio/speech уходит с Authorization: Bearer <ключ>.
    expect(server.authHeaders.first, 'Bearer test-key');

    // Стоимость: GET /api/v1/generation?id=gen_777 (total_cost).
    expect(server.paths, contains('/api/v1/generation'));
    expect(server.queries, contains('id=gen_777'));

    // A2-1: GET /generation — тоже с Authorization: Bearer <ключ>.
    final costIdx = server.methods.indexOf('GET');
    expect(costIdx, greaterThan(0));
    expect(server.authHeaders[costIdx], 'Bearer test-key');

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    final c = completed.single;
    expect(c.kind, 'audio');
    expect(c.jobId, 'gen_777');
    expect(c.localPath, endsWith('.mp3'));
    expect(await File(c.localPath).readAsBytes(), server.payload);
    expect(c.cost, isNotNull);
  });

  test('R-AUDIO-1-T-TTS-PCM: google/gemini-3.8-flash-tts — формат '
      'фиксируется pcm, сырой PCM оборачивается в WAV (24 кГц)', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    final temp = await tempDirFor('r_audio_tts_pcm');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => Directory(temp).delete(recursive: true));
    server
      ..payload = List<int>.generate(480, (i) => i % 251)
      ..contentType = 'audio/pcm'
      ..speechHeaders = <String, String>{'x-generation-id': 'gen_42'};

    // A2-6: голос обязателен и для Gemini TTS — без голоса запрос
    // отсекается локально (доки RouterAI: voice — Да, кроме случая
    // input_references).
    AudioSelectionStore.voice = 'Kore';
    // Пользователь выбрал mp3 — но google/*-tts отдают только pcm
    // (запрос с mp3 завершается ошибкой): формат фиксируется pcm.
    AudioSelectionStore.responseFormat = 'mp3';

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'google/gemini-3.8-flash-tts',
            messages: <Map<String, dynamic>>[userMessage('Проверка PCM')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    final body = jsonDecode(server.bodies.first) as Map;
    expect(body['response_format'], 'pcm');
    expect(body['voice'], 'Kore');

    // A2-1: POST /audio/speech (pcm-ветка) — с Authorization: Bearer.
    expect(server.authHeaders.first, 'Bearer test-key');

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.localPath, endsWith('.wav'));
    final saved = await File(completed.single.localPath).readAsBytes();
    // 44-байтный WAV-заголовок + исходный PCM.
    expect(saved.length, 44 + server.payload.length);
    expect(String.fromCharCodes(saved.sublist(0, 4)), 'RIFF');
    final sampleRate = saved[24] |
        (saved[25] << 8) |
        (saved[26] << 16) |
        (saved[27] << 24);
    expect(sampleRate, 24000); // Gemini TTS — 24 кГц, моно, 16 бит.
    expect(saved.sublist(44), server.payload);
  });

  test('R-AUDIO-1-T-CLONE: образец голоса уходит в input_references '
      'БЕЗ поля voice (иначе HTTP 400)', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    final temp = await tempDirFor('r_audio_clone');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => Directory(temp).delete(recursive: true));
    server
      ..payload = <int>[0xFF, 0xFB, 0x10, 0x20]
      ..contentType = 'audio/mpeg'
      ..speechHeaders = <String, String>{'x-generation-id': 'gen_900'};

    // Голос ВЫБРАН — но с прикреплённым образцом не должен уйти.
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    final sample = <int>[0x52, 0x49, 0x46, 0x46, 24, 0, 0, 0, 9, 9, 9];
    final b64 = base64Encode(sample);

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'bytedance-seed/seed-audio-1-0',
            messages: <Map<String, dynamic>>[
              userMessage(
                'Прочитай этот текст голосом с образца.',
                audioData: b64,
                audioFormat: 'wav',
              ),
            ],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    final body = jsonDecode(server.bodies.first) as Map;
    // Клонирование: input_references вместо voice (доки RouterAI).
    expect(body.containsKey('voice'), isFalse);
    final refs = body['input_references'] as List;
    expect(refs, hasLength(1));
    final ref = refs.first as Map;
    expect(ref['type'], 'input_audio');
    final ia = ref['input_audio'] as Map;
    expect(ia['data'], 'data:audio/wav;base64,$b64');

    // A2-1: POST /audio/speech (клонирование) — с Authorization: Bearer.
    expect(server.authHeaders.first, 'Bearer test-key');

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.kind, 'audio');
  });

  test('R-AUDIO-1-T-STT: POST /api/v1/audio/transcriptions, '
      'распознанный текст приходит в чат ответом', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    server.transcriptionJson =
        '{"text": "Привет, это тест распознавания.", '
        '"usage": {"seconds": 9.2, "cost": 0.19}}';

    final audioBytes = List<int>.generate(64, (i) => (i * 3) % 256);
    final b64 = base64Encode(audioBytes);

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'openai/whisper-large-v3',
            messages: <Map<String, dynamic>>[
              userMessage('', audioData: b64, audioFormat: 'mp3'),
            ],
            stream: false,
            routeHint: ModelTypes.stt,
          ),
        )
        .toList();

    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/transcriptions');
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body['model'], 'openai/whisper-large-v3');
    final ia = body['input_audio'] as Map;
    // Сырой base64 БЕЗ префикса data: (доки RouterAI).
    expect(ia['data'], b64);
    expect((ia['data'] as String).startsWith('data:'), isFalse);
    expect(ia['format'], 'mp3');

    // A2-1: POST /audio/transcriptions уходит с Authorization: Bearer.
    expect(server.authHeaders.first, 'Bearer test-key');

    final deltas = events.whereType<GenerationDelta>().toList();
    expect(deltas, hasLength(1));
    expect(deltas.single.content, 'Привет, это тест распознавания.');
  });

  test('R-AUDIO-1-T-TTS-ERROR: не-200 ответ парсится как JSON-ошибка',
      () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    final temp = await tempDirFor('r_audio_err');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => Directory(temp).delete(recursive: true));
    server
      ..speechStatus = 400
      ..errorJson = '{"error":{"message":"unknown voice"}}';

    // A2-6: голос выбран — исполняем проверку именно ПРОВАЙДЕРСКОЙ
    // ошибки, а не локальной проверки «голос обязателен».
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[userMessage('Привет')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // A2-1: «упавший» POST тоже ушёл с Authorization: Bearer <ключ>.
    expect(server.authHeaders.first, 'Bearer test-key');

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.code, 'bad_request');
    expect(failures.single.error.message, contains('unknown voice'));
    expect(events.whereType<GenCompleted>(), isEmpty);
  });

  test('A2-1-T-TTS-401: 401 от /audio/speech — Authorization был '
      'отправлен, ошибка типизируется как AuthError', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    server
      ..speechStatus = 401
      ..errorJson = '{"error":{"message":"invalid api key"}}';

    // Голос выбран — иначе запрос не дойдёт до провайдера и локальный
    // BadRequest перекроет проверку 401 -> AuthError (A2-6-T-VOICE).
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[userMessage('Привет')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // Запрос ушёл С заголовком (иначе баг «забытый Authorization»).
    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/speech');
    expect(server.authHeaders.first, 'Bearer test-key');

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<AuthError>());
    expect(events.whereType<GenCompleted>(), isEmpty);
  });

  test('A2-1-T-STT-401: 401 от /audio/transcriptions — Authorization '
      'был отправлен, ошибка типизируется как AuthError', () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    // A2-1-heal1: 401 от транскрипции задаётся СВОИМ полем
    // transcriptionStatus (ветка /transcriptions фикстуры не читает
    // speechStatus — он управляет только /speech).
    server
      ..transcriptionStatus = 401
      ..errorJson = '{"error":{"message":"invalid api key"}}';

    final b64 = base64Encode(List<int>.generate(16, (i) => i));
    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'openai/whisper-large-v3',
            messages: <Map<String, dynamic>>[
              userMessage('', audioData: b64, audioFormat: 'wav'),
            ],
            stream: false,
            routeHint: ModelTypes.stt,
          ),
        )
        .toList();

    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/transcriptions');
    expect(server.authHeaders.first, 'Bearer test-key');

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<AuthError>());
    expect(events.whereType<GenerationDelta>(), isEmpty);
  });

  test('R-AUDIO-1-T-LOCAL: озвучка ответа чата — только локальный '
      'TtsService, ни одного сетевого соединения', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final counter = _ConnectionCounter();
    HttpOverrides.global = counter;
    addTearDown(() => HttpOverrides.global = null);

    await ttsService.speakAuto('msg-local', 'Привет, локальная озвучка.');
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // Ни одного соединения: локальный путь никогда не дергает
    // /api/v1/audio/speech и не списывает баланс.
    expect(counter.connections, 0);
    expect(ttsService.activeId.value, isNull);
  });

  test('R-AUDIO-1-T-CHAT-INPUT-AUDIO: аудиофайлы кодируются в '
      'input_audio (сырой base64) для аудио-моделей чата', () async {
    final temp = await Directory.systemTemp.createTemp('r_audio_chat');
    addTearDown(() => temp.delete(recursive: true));
    final wav = File('${temp.path}/sample.wav');
    final bytes = <int>[0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4];
    await wav.writeAsBytes(bytes);

    // Активная модель принимает аудио (флаг из контроллера).
    ChatService.activeModelAcceptsAudioInput = true;
    final content = await ChatService.buildUserContent('Что сказано?', [
      PickedFileRef('sample.wav', wav.path),
    ]);
    final list = content as List;
    final audioParts = list
        .whereType<Map>()
        .where((m) => m['type'] == 'input_audio')
        .toList();
    expect(audioParts, hasLength(1));
    final ia = audioParts.first['input_audio'] as Map;
    expect(ia['data'], base64Encode(bytes));
    expect(ia['format'], 'wav');
    expect((ia['data'] as String).startsWith('data:'), isFalse);

    // Прежнее поведение для моделей без аудио-входа: файл не кодируется.
    ChatService.activeModelAcceptsAudioInput = false;
    final plain = await ChatService.buildUserContent('Что сказано?', [
      PickedFileRef('sample.wav', wav.path),
    ]);
    expect(plain, isA<String>());
    expect(plain, contains('Что сказано?'));
  });

  test('A2-6-T-STT-COST: usage.cost распознавания доходит в GenCompleted',
      () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    server.transcriptionJson =
        '{"text": "Цена распознавания", '
        '"usage": {"seconds": 9.2, "cost": 0.19}}';

    final b64 = base64Encode(List<int>.generate(32, (i) => (i * 7) % 256));
    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'openai/whisper-large-v3',
            messages: <Map<String, dynamic>>[
              userMessage('', audioData: b64, audioFormat: 'wav'),
            ],
            stream: false,
            routeHint: ModelTypes.stt,
          ),
        )
        .toList();

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.kind, 'transcription');
    expect(completed.single.cost, isNotNull);
    expect(completed.single.cost!.cost, closeTo(0.19, 0.000001));

    final deltas = events.whereType<GenerationDelta>().toList();
    expect(deltas, hasLength(1));
    expect(deltas.single.content, 'Цена распознавания');
  });

  test('A2-6-T-MULTI: два аудио распознаются оба без молчаливого выброса',
      () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);
    server.transcriptionJson =
        '{"text": "Текст файла", '
        '"usage": {"seconds": 4.0, "cost": 0.19}}';

    final b64a = base64Encode(List<int>.generate(20, (i) => i));
    final b64b = base64Encode(List<int>.generate(20, (i) => (i + 5) % 256));

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'openai/whisper-large-v3',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{
                'role': 'user',
                'content': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'type': 'input_audio',
                    'input_audio': <String, dynamic>{
                      'data': b64a,
                      'format': 'wav',
                    },
                  },
                  <String, dynamic>{
                    'type': 'input_audio',
                    'input_audio': <String, dynamic>{
                      'data': b64b,
                      'format': 'mp3',
                    },
                  },
                ],
              },
            ],
            stream: false,
            routeHint: ModelTypes.stt,
          ),
        )
        .toList();

    final posts =
        server.paths.where((p) => p.endsWith('/transcriptions')).toList();
    expect(posts, hasLength(2));

    final bodies = server.bodies.map((b) => jsonDecode(b) as Map).toList();
    expect((bodies[0]['input_audio'] as Map)['data'], b64a);
    expect((bodies[1]['input_audio'] as Map)['data'], b64b);

    final deltas = events.whereType<GenerationDelta>().toList();
    expect(deltas, hasLength(1));
    expect(deltas.single.content, 'Текст файла\nТекст файла');
  });

  test('A2-6-T-EMPTY: пустой ответ TTS 200 (mp3 и pcm) — честная ошибка '
      'без беззвучного WAV/mp3', () async {
    // ---------- mp3 ----------
    final server = await _AudioServer.start();
    addTearDown(server.close);
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    final tempMp3 = await tempDirFor('a26_empty_mp3');
    addTearDown(() => Directory(tempMp3).delete(recursive: true));

    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';
    server
      ..payload = const <int>[]
      ..contentType = 'audio/mpeg'
      ..speechHeaders = <String, String>{
        'x-generation-id': 'gen_empty_mp3',
      };

    final mp3Events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[userMessage('Пусто')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    expect(mp3Events.whereType<GenCompleted>(), isEmpty);
    final mp3Failures = mp3Events.whereType<GenerationFailure>().toList();
    expect(mp3Failures, hasLength(1));
    expect(
      mp3Failures.single.error.message,
      contains('Провайдер вернул пустое аудио'),
    );
    expect(Directory('$tempMp3/GenTech/audio').existsSync(), isFalse);

    // ---------- pcm ----------
    final tempPcm = await tempDirFor('a26_empty_pcm');
    addTearDown(() => Directory(tempPcm).delete(recursive: true));
    AudioSelectionStore.voice = 'Kore';
    AudioSelectionStore.responseFormat = 'pcm';
    server
      ..payload = const <int>[]
      ..contentType = 'audio/pcm'
      ..speechHeaders = <String, String>{
        'x-generation-id': 'gen_empty_pcm',
      };

    final pcmEvents = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'google/gemini-3.8-flash-tts',
            messages: <Map<String, dynamic>>[userMessage('Пусто')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    expect(pcmEvents.whereType<GenCompleted>(), isEmpty);
    final pcmFailures = pcmEvents.whereType<GenerationFailure>().toList();
    expect(pcmFailures, hasLength(1));
    expect(
      pcmFailures.single.error.message,
      contains('Провайдер вернул пустое аудио'),
    );
    expect(Directory('$tempPcm/GenTech/audio').existsSync(), isFalse);
  });

  test('A2-6-T-VOICE: TTS без голоса и без референса не уходит голым',
      () async {
    final server = await _AudioServer.start();
    addTearDown(server.close);

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[userMessage('Привет')],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // Локальная ошибка ДО отправки: ни одного HTTP-запроса.
    expect(server.methods, isEmpty);
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.code, 'bad_request');
    expect(failures.single.error.message, contains('голос'));
  });
}
