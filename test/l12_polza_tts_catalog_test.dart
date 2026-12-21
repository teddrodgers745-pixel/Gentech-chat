// Тесты L12-polza-tts-catalog: Polza TTS по каталогу.
//
// Живой каталог Polza (перепроверен 2026-12-16, формы записей ниже —
// как в нём): Eleven v4 и MiniMax Speech 2.8 несут
// parameters.language_code (ru есть) и parameters.response_format;
// Gemini/MAI/Deepgram — ни языка, ни формата; цена
// tts_per_million_characters есть у Eleven/MiniMax/MAI/Deepgram,
// Gemini — токенная.
//
// Acceptance:
//  - Eleven/MiniMax: ru выбирается из каталога, формат только из
//    response_format, цена за символы считается;
//  - MAI/Deepgram: русский честно unsupported (виден в аудио-секции);
//  - модель без формата в каталоге: приложение формат не изобретает
//    (поле response_format в запрос не уходит);
//  - Gemini: ни утверждения о русском, ни отрицания (unknown),
//    оценки стоимости по символам нет.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/catalog/catalog_parsing.dart';
import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/audio_executors.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/models/cost_estimate.dart';

Map<String, dynamic> _eleven() => <String, dynamic>{
      'id': 'elevenlabs/eleven-v4',
      'name': 'ElevenLabs: Eleven v4',
      'type': 'tts',
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'default': 'JBFqnCBsd6RMkjVDRZzb',
          'values': <String>['CwhRBWXzGAHq8TQ4Fs17', 'JBFqnCBsd6RMkjVDRZzb'],
        },
        'language_code': <String, dynamic>{
          'default': 'auto',
          'values': <String>['auto', 'ru', 'en'],
        },
        'response_format': <String, dynamic>{
          'default': 'mp3',
          'values': <String>['mp3', 'wav', 'pcm', 'opus'],
        },
      },
      'top_provider': <String, dynamic>{
        'pricing': <String, dynamic>{
          'tts_per_million_characters': '9732.94400000',
          'currency': 'RUB',
        },
      },
    };

Map<String, dynamic> _minimax() => <String, dynamic>{
      'id': 'minimax/speech-2.8-turbo',
      'type': 'tts',
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'default': 'Wise_Woman',
          'values': <String>['Wise_Woman', 'Friendly_Person'],
        },
        'language_code': <String, dynamic>{
          'values': <String>['ru', 'en', 'zh'],
        },
        'response_format': <String, dynamic>{
          'default': 'mp3',
          'values': <String>['mp3', 'wav', 'flac', 'pcm'],
        },
      },
      'top_provider': <String, dynamic>{
        'pricing': <String, dynamic>{
          'tts_per_million_characters': '7299.71',
          'currency': 'RUB',
        },
      },
    };

Map<String, dynamic> _mai() => <String, dynamic>{
      'id': 'microsoft/mai-voice-2',
      'type': 'tts',
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'default': 'en-US-Harper:MAI-Voice-2',
          'values': <String>[
            'en-US-Harper:MAI-Voice-2',
            'es-MX-Valeria:MAI-Voice-2',
            'fr-FR-Soleil:MAI-Voice-2',
            'de-DE-Klaus:MAI-Voice-2',
          ],
        },
      },
      'top_provider': <String, dynamic>{
        'pricing': <String, dynamic>{
          'tts_per_million_characters': '2676.56',
          'currency': 'RUB',
        },
      },
    };

Map<String, dynamic> _deepgram() => <String, dynamic>{
      'id': 'deepgram/aura-2',
      'type': 'tts',
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'default': 'aura-2-thalia-en',
          'values': <String>[
            'aura-2-thalia-en',
            'aura-2-agustina-es',
            'aura-2-agathe-fr',
          ],
        },
      },
      'top_provider': <String, dynamic>{
        'pricing': <String, dynamic>{
          'tts_per_million_characters': '3649.85',
          'currency': 'RUB',
        },
      },
    };

Map<String, dynamic> _gemini() => <String, dynamic>{
      'id': 'google/gemini-3.1-flash-tts-preview',
      'type': 'tts',
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'default': 'Kore',
          'values': <String>['Zephyr', 'Puck', 'Kore'],
        },
      },
      'top_provider': <String, dynamic>{
        'pricing': <String, dynamic>{
          'prompt_per_million': '125.8283',
          'completion_per_million': '2516.566',
          'currency': 'RUB',
        },
      },
    };

AudioVoiceCapabilities _caps(Map<String, dynamic> raw) {
  final entries = parseModelsList(
    <String, dynamic>{
      'data': <dynamic>[raw],
    },
    'https://polza.ai/api/v1',
  );
  expect(entries, hasLength(1));
  return AudioVoiceCapabilities.resolve(
    entry: entries.single,
    connectionId: 'polza',
    modelId: entries.single.id,
  );
}

/// Сервер-двойник Polza: POST /audio/speech отдаёт заданные байты и
/// content-type, GET /generation — 404 (фактической стоимости нет).
class _FakePolza {
  _FakePolza._(this._server);
  final HttpServer _server;
  final List<String> bodies = <String>[];
  List<int> payload = const <int>[];
  String contentType = 'audio/wav';
  Map<String, String> headers = const <String, String>{};

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_FakePolza> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = _FakePolza._(server);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      fake.bodies.add(body);
      final rsp = req.response;
      if (req.uri.path.endsWith('/generation')) {
        rsp.statusCode = 404;
        rsp.write('{"error":{"message":"not found"}}');
      } else {
        rsp.statusCode = 200;
        fake.headers.forEach(rsp.headers.set);
        rsp.headers.contentType = ContentType.parse(fake.contentType);
        rsp.add(fake.payload);
      }
      await rsp.close();
    });
    return fake;
  }

  Future<void> close() => _server.close(force: true);
}

Future<List<GenerationEvent>> _runSpeech(
  _FakePolza server,
  String model,
  String text,
  Map<String, dynamic> params,
) {
  return AudioSpeechExecutor()
      .run(
        GenerationRequest(
          baseUrl: '${server.base}/api/v1',
          apiKey: 'test-key',
          model: model,
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': text},
          ],
          stream: false,
          parameters: params,
        ),
      )
      .toList();
}

void main() {
  setUp(AudioSelectionStore.reset);

  test('Eleven: язык/формат/цена только из каталога, ru выбирается', () {
    final caps = _caps(_eleven());
    expect(caps.languages, <String>['auto', 'ru', 'en']);
    expect(caps.formats, <String>['mp3', 'wav', 'pcm', 'opus']);
    expect(caps.formatDefault, 'mp3');
    expect(caps.russianSupport, AudioRussianSupport.supported);
    expect(caps.ttsPricePerMillionChars, closeTo(9732.944, 0.001));
    expect(caps.ttsCurrency, 'RUB');

    final params = caps.requestParameters(
      voice: 'JBFqnCBsd6RMkjVDRZzb',
      format: 'wav',
      language: 'ru',
    );
    expect(params['response_format'], 'wav');
    expect(params['language_code'], 'ru');
    // Формат вне каталога не отправляется — берётся дефолт каталога.
    expect(
      caps.requestParameters(voice: 'x', format: 'aac')['response_format'],
      'mp3',
    );
    // Цена за символы: 1000 символов.
    expect(
      caps.estimateCostForText('а' * 1000),
      closeTo(9.732944, 0.000001),
    );
  });

  test('MiniMax: ru из каталога, формат из response_format', () {
    final caps = _caps(_minimax());
    expect(caps.languages.first, 'ru');
    expect(caps.russianSupport, AudioRussianSupport.supported);
    expect(caps.formats, <String>['mp3', 'wav', 'flac', 'pcm']);
    final params = caps.requestParameters(voice: 'Wise_Woman');
    expect(params['language_code'], 'ru');
    expect(params['response_format'], 'mp3');
  });

  test('MAI/Deepgram: без language_code русский unknown (L13: локали голосов не доказательство), формат не изобретается', () {
    for (final raw in <Map<String, dynamic>>[_mai(), _deepgram()]) {
      final caps = _caps(raw);
      expect(caps.languages, isEmpty);
      expect(caps.formats, isEmpty);
      expect(caps.russianSupport, AudioRussianSupport.unknown);
      final params = caps.requestParameters(voice: caps.voices.first);
      expect(params.containsKey('response_format'), isFalse);
      expect(params.containsKey('language_code'), isFalse);
      // Цена за символы в каталоге есть — оценка считается.
      expect(caps.estimateCostForText('привет'), isNotNull);
    }
  });

  test('Gemini: русский unknown, формата и tts-цены нет', () {
    final caps = _caps(_gemini());
    expect(caps.russianSupport, AudioRussianSupport.unknown);
    expect(caps.formats, isEmpty);
    expect(caps.languages, isEmpty);
    expect(caps.ttsPricePerMillionChars, isNull);
    expect(caps.estimateCostForText('привет'), isNull);
    final params = caps.requestParameters(voice: 'Kore', format: 'mp3');
    expect(params.containsKey('response_format'), isFalse);
    expect(params.containsKey('language_code'), isFalse);
  });

  test('CostEstimator: tts-цена за символы, токенная — unknown', () {
    final mai = parseModelsList(
      <String, dynamic>{
        'data': <dynamic>[_mai()],
      },
      'https://polza.ai/api/v1',
    ).single;
    final estimate = CostEstimator.estimate(
      modelId: mai.id,
      prompt: 'а' * 1000,
      mediaParams: mai.mediaParams,
    );
    expect(estimate.isKnown, isTrue);
    expect(estimate.estimatedUsd, closeTo(2.67656, 0.000001));
    expect(estimate.currency, 'RUB');

    final gemini = parseModelsList(
      <String, dynamic>{
        'data': <dynamic>[_gemini()],
      },
      'https://polza.ai/api/v1',
    ).single;
    final unknown = CostEstimator.estimate(
      modelId: gemini.id,
      prompt: 'привет',
      mediaParams: gemini.mediaParams,
    );
    expect(unknown.isKnown, isFalse);
  });

  test(
      'Исполнитель MAI: без response_format в запросе, готовый WAV '
      'сохраняется как есть, стоимость — оценка по каталогу', () async {
    final server = await _FakePolza.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l12_mai');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    ArtifactMaterializer.documentsDirOverride = temp.path;
    // Готовый WAV-контейнер (RIFF....WAVE + данные).
    server
      ..payload = <int>[
        0x52, 0x49, 0x46, 0x46, 36, 0, 0, 0, 0x57, 0x41, 0x56, 0x45, 1, 2, 3,
      ]
      ..contentType = 'audio/wav';

    final caps = _caps(_mai());
    final text = 'а' * 1000;
    final events = await _runSpeech(
      server,
      caps.modelId,
      text,
      caps.requestParameters(voice: 'es-MX-Valeria:MAI-Voice-2'),
    );
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body.containsKey('response_format'), isFalse);
    expect(body.containsKey('language_code'), isFalse);
    expect(body['voice'], 'es-MX-Valeria:MAI-Voice-2');

    expect(events.whereType<GenerationFailure>(), isEmpty);
    final done = events.whereType<GenCompleted>().single;
    expect(done.localPath, endsWith('.wav'));
    // Контейнер не обёрнут повторно: байты как пришли.
    expect(await File(done.localPath).readAsBytes(), server.payload);
    // Факта нет (нет X-Generation-Id) — оценка по цене за символы.
    expect(done.cost, isNotNull);
    expect(done.cost!.isEstimate, isTrue);
    expect(done.cost!.cost, closeTo(2.67656, 0.000001));
    expect(done.cost!.currency, 'RUB');
  });

  test(
      'Исполнитель Gemini Polza: формат не отправляется, сырой PCM '
      'оборачивается в WAV 24 кГц', () async {
    final server = await _FakePolza.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l12_gemini');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    ArtifactMaterializer.documentsDirOverride = temp.path;
    server
      ..payload = <int>[0, 0, 16, 0, 32, 0, 48, 0]
      ..contentType = 'audio/pcm';

    final caps = _caps(_gemini());
    final events = await _runSpeech(
      server,
      caps.modelId,
      'Привет!',
      caps.requestParameters(voice: 'Kore'),
    );
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body.containsKey('response_format'), isFalse);

    final done = events.whereType<GenCompleted>().single;
    expect(done.localPath, endsWith('.wav'));
    final bytes = await File(done.localPath).readAsBytes();
    expect(bytes.length, 44 + server.payload.length);
    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
    // Частота дискретизации в заголовке — 24000 (Gemini TTS).
    final rate = bytes[24] |
        (bytes[25] << 8) |
        (bytes[26] << 16) |
        (bytes[27] << 24);
    expect(rate, 24000);
    // Токенная цена: оценки нет, факт провайдер не вернул.
    expect(done.cost, isNull);
  });

  test(
      'Исполнитель Eleven: language_code=ru и формат каталога уходят '
      'в запрос, MP3 сохраняется по факту ответа', () async {
    final server = await _FakePolza.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l12_eleven');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    ArtifactMaterializer.documentsDirOverride = temp.path;
    server
      ..payload = <int>[0xFF, 0xFB, 0x90, 0x00, 7, 8, 9]
      ..contentType = 'audio/mpeg';

    final caps = _caps(_eleven());
    final events = await _runSpeech(
      server,
      caps.modelId,
      'Привет, мир!',
      caps.requestParameters(
        voice: 'JBFqnCBsd6RMkjVDRZzb',
        format: 'mp3',
        language: 'ru',
      ),
    );
    final body = jsonDecode(server.bodies.first) as Map;
    expect(body['response_format'], 'mp3');
    expect(body['language_code'], 'ru');
    final done = events.whereType<GenCompleted>().single;
    expect(done.localPath, endsWith('.mp3'));
    expect(await File(done.localPath).readAsBytes(), server.payload);
  });

  test(
      'Исполнитель Polza JSON-конверт: base64 PCM распаковывается, '
      'WAV 24 кГц, стоимость — факт usage.cost_rub', () async {
    final server = await _FakePolza.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l12_json');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    ArtifactMaterializer.documentsDirOverride = temp.path;
    final pcm = <int>[0, 0, 16, 0, 32, 0, 48, 0];
    server
      ..payload = utf8.encode(jsonEncode(<String, dynamic>{
        'audio': base64Encode(pcm),
        'contentType': 'audio/pcm',
        'model': 'google/gemini-3.1-flash-tts-preview',
        'usage': <String, dynamic>{'characters': 7, 'cost_rub': 0.42},
      }))
      ..contentType = 'application/json';

    final caps = _caps(_gemini());
    final events = await _runSpeech(
      server,
      caps.modelId,
      'Привет!',
      caps.requestParameters(voice: 'Kore'),
    );
    expect(events.whereType<GenerationFailure>(), isEmpty);
    final done = events.whereType<GenCompleted>().single;
    expect(done.localPath, endsWith('.wav'));
    final bytes = await File(done.localPath).readAsBytes();
    // В файле — распакованый PCM, а не JSON-текст конверта.
    expect(bytes.length, 44 + pcm.length);
    expect(bytes.sublist(44), pcm);
    final rate = bytes[24] |
        (bytes[25] << 8) |
        (bytes[26] << 16) |
        (bytes[27] << 24);
    expect(rate, 24000);
    // Факт провайдера, не оценка и не «неизвестна».
    expect(done.cost, isNotNull);
    expect(done.cost!.isEstimate, isFalse);
    expect(done.cost!.cost, closeTo(0.42, 0.000001));
    expect(done.cost!.currency, 'RUB');
  });

  test('Исполнитель Polza JSON без аудио: честная ошибка, не шипение',
      () async {
    final server = await _FakePolza.start();
    addTearDown(server.close);
    final temp = await Directory.systemTemp.createTemp('l12_json_empty');
    addTearDown(() => ArtifactMaterializer.documentsDirOverride = null);
    addTearDown(() => temp.delete(recursive: true));
    ArtifactMaterializer.documentsDirOverride = temp.path;
    server
      ..payload = utf8.encode('{"model":"google/gemini-3.1-flash-tts-preview"}')
      ..contentType = 'application/json';

    final caps = _caps(_gemini());
    final events = await _runSpeech(
      server,
      caps.modelId,
      'Привет!',
      caps.requestParameters(voice: 'Kore'),
    );
    expect(events.whereType<GenCompleted>(), isEmpty);
    expect(events.whereType<GenerationFailure>(), hasLength(1));
  });
}
