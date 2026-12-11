// Тесты L1-tts-send: аудио-типы каталога (tts/stt) маршрутизируются в
// аудио-отправку ДО guard'а R6 в chat_screen._send(); guard сохранён
// для по-настоящему неподдерживаемых типов (music, embedding, ...).
//
// Проверяется полный путь payload'а чата до RouterAI: решения о
// маршруте (audioSendRouteFor — та же функция, которую применяет
// _send()), сборка контента (ChatService.buildUserContent — так же, как
// в _sendAudioSpeech/_sendAudioTranscription) и отправка через
// GenerationService (routeHint tts/stt -> AudioSpeechExecutor /
// AudioTranscriptionExecutor) на живой сервер-двойник.
//
// L1-tts-send-heal2 (лог CI run 47696867321, шаг 10 Run tests,
// единственное падение L1-T-TTS-SEND на 156:5 — «Expected: empty /
// Actual: [GenerationFailure(unknown)]»): причина в фикстуре теста, а
// не в приложении. AudioSpeechExecutor (R-AUDIO-1) материализует ответ
// POST /audio/speech в файл через
// ArtifactMaterializer.materializeAudioBytes; фикстура создавала
// temp-каталог, но НИКОГДА не задавала
// ArtifactMaterializer.documentsDirOverride — материализация шла через
// path_provider, в тест-окружении получала MissingPluginException,
// materializeAudioBytes возвращал null, и исполнитель честно отдавал
// последним событием UnknownGenError («Не удалось сохранить
// синтезированное аудио», код 'unknown') — ровно
// GenerationFailure(unknown) из лога. Тест до этого прогона никогда не
// выполнялся: heal1 правил ошибку компиляции самого тест-файла, поэтому
// падение проявилось впервые. Фикс — тот же паттерн, что в зелёных
// R-AUDIO-1-тестах (test/r_audio_1_routerai_audio_test.dart, функция
// tempDirFor): каталог аудио переопределяется на temp-каталог теста до
// вызова GenerationService.generate. Продакшен не менялся.
//
// A2-1: POST /audio/speech, POST /audio/transcriptions и
// GET /generation?id= уходят с Authorization: Bearer <ключ>
// (ключ — request.apiKey, префикс 'Bearer ' снят); 401 маппится
// в AuthError, а не в generic-ошибку.
//
// A2-6: TTS-модели требуют голос (доки RouterAI: voice — обязательный,
// кроме клонирования по input_references). Тесты, которые проверяют
// доставку запроса до провайдера, явно выбирают голос в
// AudioSelectionStore — как это делает панель «Озвучка».

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/generation/audio_send_route.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/gen_error.dart' show AuthError;
import '../lib/services/chat_service.dart';

/// Сервер-двойник RouterAI: POST /api/v1/audio/speech возвращает сырые
/// байты аудио (+ X-Generation-Id), GET /api/v1/generation?id= —
/// total_cost, POST /api/v1/audio/transcriptions — JSON text+usage.
/// A2-1: сервер записывает заголовок Authorization каждого запроса.
class _FakeServer {
  _FakeServer._(this._server);

  final HttpServer _server;
  final List<String> methods = <String>[];
  final List<String> paths = <String>[];
  final List<String> queries = <String>[];
  final List<String> bodies = <String>[];
  final List<String> authHeaders = <String>[];

  // Ответ на POST /audio/speech.
  int speechStatus = 200;
  List<int> payload = const <int>[];
  String contentType = 'audio/mpeg';
  Map<String, String> speechHeaders = const <String, String>{
    'x-generation-id': 'gen_l1',
  };
  String errorJson = '{"error":{"message":"bad voice"}}';

  // Ответ на GET /generation (total_cost, в рублях).
  String costJson = '{"total_cost": 0.42}';

  // Ответ на POST /audio/transcriptions.
  String transcriptionJson =
      '{"text": "Привет, это тест распознавания.", '
      '"usage": {"seconds": 9.2, "cost": 0.19}}';

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_FakeServer> start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final srv = _FakeServer._(s);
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
        rsp.statusCode = 200;
        rsp.headers.contentType = ContentType.json;
        rsp.write(srv.transcriptionJson);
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

void main() {
  setUp(() {
    AudioSelectionStore.reset();
    ChatService.activeModelAcceptsAudioInput = false;
  });

  test('L1-T-TTS-SEND: tts-маршрут озвучки — POST /audio/speech несёт '
      'текст, голос и формат из панели, ответ — аудио-часть без ошибки',
      () async {
    final server = await _FakeServer.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l1_tts');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    // HEAL (L1-tts-send-heal2, лог CI run 47696867321): каталог аудио
    // переопределяется на temp-каталог теста — иначе материализация mp3
    // в AudioSpeechExecutor идёт через path_provider
    // (MissingPluginException в тест-окружении), materializeAudioBytes
    // возвращает null, и исполнитель отдаёт UnknownGenError
    // («Не удалось сохранить синтезированное аудио», код 'unknown') —
    // именно его ловил expect на GenerationFailure ниже. Тот же
    // паттерн, что в test/r_audio_1_routerai_audio_test.dart.
    ArtifactMaterializer.documentsDirOverride = temp.path;
    server
      ..payload = <int>[0xFF, 0xFB, 0x90, 0x00, 7, 8, 9]
      ..contentType = 'audio/mpeg'
      ..speechHeaders = <String, String>{'x-generation-id': 'gen_l1'};

    // Панель «Озвучка» выбрала голос и формат (R-AUDIO-1).
    // HEAL (L1-tts-send-heal1, лог CI run 47696026966, Analyze Code:
    // «The setter 'voice' isn't defined for the type 'Type'»):
    // AudioSelectionStore — класс со СТАТИЧЕСКИМИ setter'ами voice /
    // responseFormat (см. AudioSpeechExecutor и r_audio_1-тест);
    // каскад `AudioSelectionStore..voice = ...` применялся к литералу
    // типа (Type), где этих instance-setter'ов нет. Обычные присваивания.
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    // Маршрут отправки: tts НЕ блокируется guard'ом R6 — та же функция,
    // которую применяет chat_screen._send() ДО guard'а.
    expect(audioSendRouteFor(ModelTypes.tts), ModelTypes.tts);

    // Ровно тот GenerationRequest, который собирает _sendAudioSpeech:
    // текст пользователя (buildUserContent без вложений = чистый текст),
    // stream: false, routeHint 'tts'.
    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': 'Привет, мир!'},
            ],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // POST ушёл именно в /audio/speech с телом из доков RouterAI:
    // текст + голос + формат.
    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/speech');
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body['model'], 'x-ai/grok-voice-tts-1.0');
    expect(body['input'], 'Привет, мир!');
    expect(body['voice'], 'eve');
    expect(body['response_format'], 'mp3');

    // A2-1: POST /audio/speech уходит с Authorization: Bearer <ключ>.
    expect(server.authHeaders.first, 'Bearer test-key');

    // A2-1: GET /generation?id=... (стоимость) — тоже с Authorization.
    expect(server.methods, contains('GET'));
    final costIdx = server.methods.indexOf('GET');
    expect(server.paths[costIdx], '/api/v1/generation');
    expect(server.authHeaders[costIdx], 'Bearer test-key');

    // Карточки ошибки нет: guard больше не перехватывает tts.
    expect(events.whereType<GenerationFailure>(), isEmpty);

    // Результат — проигрываемое аудио (kind 'audio', локальный файл
    // Documents/GenTech/audio), стоимость подтянута по X-Generation-Id.
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    final c = completed.single;
    expect(c.kind, 'audio');
    expect(c.localPath, endsWith('.mp3'));
    expect(await File(c.localPath).readAsBytes(), server.payload);
    expect(c.cost, isNotNull);
  });

  test('L1-T-STT-SEND: stt-маршрут распознавания — вложение кодируется '
      'в input_audio, текст транскрипции приходит в чат без ошибки',
      () async {
    final server = await _FakeServer.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l1_stt');
    addTearDown(() => temp.delete(recursive: true));
    final wav = File('${temp.path}/sample.wav');
    final bytes = <int>[0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4];
    await wav.writeAsBytes(bytes);

    expect(audioSendRouteFor(ModelTypes.stt), ModelTypes.stt);

    // Тот же путь сборки контента, что в _sendAudioTranscription:
    // STT-модель принимает аудио по определению, вложение кодируется
    // в input_audio-части (сырой base64).
    ChatService.activeModelAcceptsAudioInput = true;
    final apiContent = await ChatService.buildUserContent('Что сказано?', [
      PickedFileRef('sample.wav', wav.path),
    ]);

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'openai/whisper-large-v3',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': apiContent},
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
    expect(ia['format'], 'wav');
    // Сырой base64 БЕЗ префикса data: (доки RouterAI).
    expect((ia['data'] as String).startsWith('data:'), isFalse);
    expect(ia['data'], base64Encode(bytes));

    // A2-1: POST /audio/transcriptions уходит с Authorization: Bearer.
    expect(server.authHeaders.first, 'Bearer test-key');

    // Нет ошибки «не поддерживается» — есть текст транскрипции.
    expect(events.whereType<GenerationFailure>(), isEmpty);
    final deltas = events.whereType<GenerationDelta>().toList();
    expect(deltas, hasLength(1));
    expect(deltas.single.content, 'Привет, это тест распознавания.');
  });

  test('A2-1-T-TTS-401: 401 от /audio/speech маппится в AuthError — '
      'POST при этом УШЁЛ с Authorization: Bearer <ключ>', () async {
    final server = await _FakeServer.start();
    addTearDown(server.close);
    server
      ..speechStatus = 401
      ..errorJson = '{"error":{"message":"invalid api key"}}';

    // A2-1: даже «упавший» запрос должен дойти до провайдера: голос
    // выбран, чтобы исполнитель не остановился на локальной проверке
    // A2-6-T-VOICE (голос обязателен для TTS).
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': 'Привет'},
            ],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // Заголовок был отправлен (упал именно из-за провайдера, не из-за
    // отсутствия Authorization в запросе).
    expect(server.methods.first, 'POST');
    expect(server.paths.first, '/api/v1/audio/speech');
    expect(server.authHeaders.first, 'Bearer test-key');

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<AuthError>());
    expect(events.whereType<GenCompleted>(), isEmpty);
  });

  test('L1-T-GUARD-KEPT: служебные типы без маршрута остаются под '
      'guard\'ом R6 с той же понятной карточкой ошибки', () {
    // Аудио-маршруты получают ТОЛЬКО tts/stt.
    expect(audioSendRouteFor(ModelTypes.tts), ModelTypes.tts);
    expect(audioSendRouteFor(ModelTypes.stt), ModelTypes.stt);

    // Все прочие типы — без аудио-маршрута: guard R6 их блокирует.
    expect(audioSendRouteFor('music'), isNull);
    expect(audioSendRouteFor('embedding'), isNull);
    expect(audioSendRouteFor('classification'), isNull);
    expect(audioSendRouteFor(ModelTypes.text), isNull);
    expect(audioSendRouteFor(ModelTypes.image), isNull);
    expect(audioSendRouteFor(ModelTypes.video), isNull);
    expect(audioSendRouteFor(ModelTypes.unknown), isNull);
    expect(audioSendRouteFor(''), isNull);
    // Регистронезависимость резолва — как в ModelTypeOverrideStore.
    expect(audioSendRouteFor('TTS'), ModelTypes.tts);
    expect(audioSendRouteFor(' StT '), ModelTypes.stt);

    // Текст карточки ошибки guard'а понятен и называет тип модели.
    final message = unsupportedChatTypeMessage('music');
    expect(message, contains('music'));
    expect(message, contains('не поддерживается'));
    // Устаревшая формулировка «аудио-режим ещё не реализован» убрана:
    // аудио-режим (tts/stt) реализован и в guard больше не попадает.
    expect(message.contains('аудио-режим ещё не реализован'), isFalse);
  });

  test('L1-T-TTS-ERROR: ошибка провайдера доходит до чата карточкой '
      'ошибки, а не guard-блокировкой отправки', () async {
    final server = await _FakeServer.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l1_err');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    server
      ..speechStatus = 400
      ..errorJson = '{"error":{"message":"unknown voice"}}';

    // Голос выбран — запрос доходит до провайдера, и тест проверяет
    // карточку именно ПРОВАЙДЕРСКОЙ ошибки, а не локальную проверку
    // A2-6-T-VOICE.
    AudioSelectionStore.voice = 'eve';
    AudioSelectionStore.responseFormat = 'mp3';

    // Маршрут пройден (не guard), ошибка уже от провайдера.
    expect(audioSendRouteFor(ModelTypes.tts), ModelTypes.tts);
    final events = await GenerationService()
        .generate(
          GenerationRequest(
            baseUrl: '${server.base}/api/v1',
            apiKey: 'test-key',
            model: 'x-ai/grok-voice-tts-1.0',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': 'Привет'},
            ],
            stream: false,
            routeHint: ModelTypes.tts,
          ),
        )
        .toList();

    // A2-1: даже «упавший» POST ушёл с Authorization: Bearer <ключ>.
    expect(server.authHeaders.first, 'Bearer test-key');

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.code, 'bad_request');
    expect(failures.single.error.message, contains('unknown voice'));
    expect(events.whereType<GenCompleted>(), isEmpty);
  });
}
