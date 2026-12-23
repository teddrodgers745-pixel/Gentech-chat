// L10-voice-deadend: голоса озвучки берутся из каталога/документации
// выбранного провайдера, а не из захардкоженных шаблонов.
//
// Приёмка:
//  - L10-VOICE-T-CATALOG: два голоса в каталоге, голос обязателен —
//    выбор второго уходит ровно одним POST с Authorization: Bearer
//    <ключ подключения> и без другого голоса;
//  - L10-VOICE-T-NOLIST: обязательный voice без списка — нет ложного
//    «авто», доступен ручной ввод ID голоса и ссылка на документацию;
//  - L10-VOICE-T-OPTIONAL: документированный необязательный voice —
//    POST без поля voice, дефолт не выдумывается;
//  - L10-VOICE-T-CLONE: образец клонирования виден/удаляется, уходит
//    в input_references, voice одновременно отсутствует; кодирование
//    образца не зависит от глобального флага активной модели;
//  - L10-VOICE-T-GROK: путь grok с подтверждённым eve сохраняется,
//    повтор использует снимок исходного выбора, а не текущий выбор
//    другой модели.
//
// L10-voice-deadend-heal1 (лог CI run 49366793631, шаг 9 Analyze Code):
//  - все 5 тестов использовали виджет-API (`tester.pumpWidget`/`tap`/
//    `enterText`), но были объявлены как `test(...)` — параметра
//    `tester` в колбэке `test` нет (18 ошибок undefined_identifier).
//    Переведены на `testWidgets`;
//  - добавлен импорт AttachmentStrip (undefined_identifier на 372:53);
//  - реальная сеть/диск (локальный HttpServer, временные файлы,
//    POST /audio/speech через GenerationService) внутри testWidgets
//    выполняются через `tester.runAsync` + HttpOverrides.
//    runWithHttpOverrides(_RealHttpOverrides()): TestWidgetsFlutterBinding
//    ставит глобальную 400-заглушку HTTP и fake-async-зону, в которой
//    настоящий I/O без runAsync не завершается; зонный override
//    возвращает настоящий dart:io HttpClient (тот же приём, что в
//    i2/f1-тестах). Проверяемые контракты не менялись.
//
// L10-voice-deadend-heal2 (лог CI run 49367645634, шаг 10 Run tests,
// единственное падение — L10-VOICE-T-CATALOG: google_fonts пытался
// скачать Literata-Regular с fonts.gstatic.com и бросил необработанное
// исключение «Failed to load font ...» — в виджет-тестах
// TestWidgetsFlutterBinding подменяет HTTP заглушкой 400, а этот набор
// не запрещал runtime-fetching google_fonts, в отличие от g1/g2/
// r_media-тестов). Фикс: GoogleFonts.config.allowRuntimeFetching = false
// в main() — документированный способ тестировать google_fonts без
// сети (шрифт тихо подменяется fallback'ом). Продакшен не менялся.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/core/catalog/catalog_entry.dart';
import '../lib/core/catalog/parsing/routerai_parser.dart';
import '../lib/core/generation/artifact_materializer.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/attachment_draft.dart';
import '../lib/models/model_config.dart';
import '../lib/services/chat_service.dart';
import '../lib/widgets/attachment_strip.dart';

/// Возвращает НАСТОЯЩИЙ dart:io HttpClient: TestWidgetsFlutterBinding
/// подменяет HTTP-слой 400-заглушкой, runWithHttpOverrides открывает
/// реальную сеть для тела в зоне (паттерн i2/f1).
class _RealHttpOverrides extends HttpOverrides {}

/// Реальная асинхронная работа (локальный HttpServer, файлы, HTTP к
/// нему) в зоне с настоящим сетевым клиентом — обязательно через
/// tester.runAsync: fake-async-зона testWidgets реальные сокеты/файлы
/// не продвигает.
Future<T?> _real<T>(WidgetTester tester, Future<T> Function() body) {
  return tester.runAsync<T>(
    () => HttpOverrides.runWithHttpOverrides<Future<T>>(
      body,
      _RealHttpOverrides(),
    ),
  );
}

class _VoiceServer {
  _VoiceServer._(this._server);

  final HttpServer _server;
  final List<String> methods = <String>[];
  final List<String> paths = <String>[];
  final List<String> bodies = <String>[];
  final List<String> authHeaders = <String>[];

  List<int> payload = <int>[0xFF, 0xFB, 0x90, 0x00, 1, 2, 3, 4];
  String contentType = 'audio/mpeg';
  int speechStatus = 200;
  String errorJson = '{"error":{"message":"bad request"}}';

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');

  static Future<_VoiceServer> start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final srv = _VoiceServer._(s);
    s.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      srv.methods.add(req.method);
      srv.paths.add(req.uri.path);
      srv.bodies.add(body);
      srv.authHeaders.add(req.headers.value('authorization') ?? '');
      final rsp = req.response;
      if (req.uri.path.endsWith('/generation')) {
        rsp.statusCode = 200;
        rsp.headers.contentType = ContentType.json;
        rsp.write('{"total_cost": 0.25}');
      } else if (srv.speechStatus == 200) {
        rsp.statusCode = 200;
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

  int get postCount => methods.where((m) => m == 'POST').length;
}

CatalogEntry _entryFromCatalogJson(Map<String, dynamic> model) {
  final entries = RouterAiParser.parseCatalogResponse(
    jsonEncode(<String, dynamic>{'data': <Map<String, dynamic>>[model]}),
    'routerai',
  );
  expect(entries, hasLength(1));
  return entries.single;
}

Widget _composerHost(
  AudioVoiceCapabilities caps, {
  List<AttachmentDraft> attachments = const <AttachmentDraft>[],
  ValueChanged<int>? onRemove,
  TextEditingController? controller,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          controller: controller ?? TextEditingController(),
          modelType: ModelTypes.tts,
          audioCapabilities: caps,
          mediaAttachments: attachments,
          onRemoveMediaAttachment: onRemove,
        ),
      ),
    ),
  );
}

Future<List<GenerationEvent>> _generateSpeech({
  required _VoiceServer server,
  required String model,
  required String apiKey,
  required dynamic content,
  required Map<String, dynamic> parameters,
}) {
  return GenerationService()
      .generate(
        GenerationRequest(
          baseUrl: '${server.base}/api/v1',
          apiKey: apiKey,
          model: model,
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': content},
          ],
          stream: false,
          parameters: parameters,
          routeHint: ModelTypes.tts,
        ),
      )
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // L10-voice-deadend-heal2: google_fonts в виджет-тестах НЕ должен
  // ходить в сеть. TestWidgetsFlutterBinding подменяет HTTP заглушкой
  // 400, и попытка загрузки Literata-Regular с fonts.gstatic.com
  // бросала необработанное исключение «Failed to load font ...»,
  // роняя L10-VOICE-T-CATALOG (тот же приём, что в g1/g2/r_media-
  // тестах). Шрифт тихо подменяется fallback'ом.
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    AudioSelectionStore.reset();
    ChatService.activeModelAcceptsAudioInput = false;
  });

  testWidgets('L10-VOICE-T-CATALOG: два голоса в каталоге, голос обязателен — '
      'выбранный второй уходит ровно одним POST без другого голоса',
      (tester) async {
    final entry = _entryFromCatalogJson(<String, dynamic>{
      'id': 'test/tts-catalog',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'values': <String>['alpha', 'beta'],
          'required': true,
        },
      },
    });
    expect(entry.type, 'tts');
    expect(entry.mediaParams['voices'], <String>['alpha', 'beta']);
    expect(entry.mediaParams['voice_required'], true);

    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.voices, <String>['alpha', 'beta']);
    expect(caps.requirement, AudioVoiceRequirement.required);

    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _composerHost(caps, controller: controller),
    );
    await tester.pump();
    expect(find.text('Голос: авто'), findsNothing);
    // L14: параметры озвучки раскрываются нажатием.
    await tester.tap(find.text('Выбрать голос'));
    await tester.pumpAndSettle();
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);

    await tester.tap(find.text('beta'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(AudioSelectionStore.voice, 'beta');

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10_voice_catalog'),
    ))!;
    final server = (await _real(tester, _VoiceServer.start))!;
    try {
      ArtifactMaterializer.documentsDirOverride = tempDir.path;
      final params = caps.requestParameters(
        voice: AudioSelectionStore.voice,
        format: 'mp3',
      );
      final events = await _real(
        tester,
        () => _generateSpeech(
          server: server,
          model: entry.id,
          apiKey: 'selected-key',
          content: 'Привет, мир!',
          parameters: params,
        ),
      );

      expect(
        events!.whereType<GenerationFailure>(),
        isEmpty,
      );
      expect(server.postCount, 1);
      expect(server.authHeaders.first, 'Bearer selected-key');
      expect(server.paths.first, '/api/v1/audio/speech');
      final body = jsonDecode(server.bodies.first) as Map;
      expect(body['model'], 'test/tts-catalog');
      expect(body['input'], 'Привет, мир!');
      expect(body['voice'], 'beta');
      expect(body['voice'], isNot('alpha'));
      expect(body['response_format'], anyOf('mp3', 'pcm'));
      expect(body.containsKey('input_references'), isFalse);
      expect(jsonEncode(body).contains('alpha'), isFalse);
    } finally {
      ArtifactMaterializer.documentsDirOverride = null;
      await tester.runAsync(() async {
        await server.close();
        await tempDir.delete(recursive: true);
      });
    }
  });

  testWidgets('L10-VOICE-T-NOLIST: обязательный voice без списка — нет «авто», '
      'есть ручной ID голоса, пояснение и ссылка на документацию',
      (tester) async {
    final entry = _entryFromCatalogJson(<String, dynamic>{
      'id': 'test/tts-no-list',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{'required': true},
      },
    });
    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.requirement, AudioVoiceRequirement.required);
    expect(caps.voices, isEmpty);

    await tester.pumpWidget(_composerHost(caps));
    await tester.pump();

    expect(find.text('Голос: авто'), findsNothing);
    final input = find.byKey(const ValueKey('l10_voice_id_input'));
    expect(input, findsOneWidget);
    expect(find.textContaining('ID голоса'), findsWidgets);
    expect(find.textContaining('другую модель'), findsWidgets);
    expect(find.textContaining('routerai.ru'), findsWidgets);

    await tester.enterText(input, 'documented-voice-id');
    await tester.pump();
    expect(AudioSelectionStore.voice, 'documented-voice-id');
  });

  testWidgets('L10-VOICE-T-OPTIONAL: документированный необязательный voice — '
      'отправка без voice, дефолт UI не выдумывается', (tester) async {
    final entry = _entryFromCatalogJson(<String, dynamic>{
      'id': 'test/tts-optional',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'values': <String>['alpha'],
          'required': false,
        },
      },
    });
    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.requirement, AudioVoiceRequirement.optional);

    await tester.pumpWidget(_composerHost(caps));
    await tester.pump();
    expect(AudioSelectionStore.voice, isNull);
    expect(find.text('Голос: авто'), findsNothing);

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10_voice_optional'),
    ))!;
    final server = (await _real(tester, _VoiceServer.start))!;
    try {
      ArtifactMaterializer.documentsDirOverride = tempDir.path;
      final params = caps.requestParameters(
        voice: AudioSelectionStore.voice,
        format: 'mp3',
      );
      expect(params.containsKey('voice'), isFalse);

      final events = await _real(
        tester,
        () => _generateSpeech(
          server: server,
          model: entry.id,
          apiKey: 'key-optional',
          content: 'Без голоса',
          parameters: params,
        ),
      );

      expect(events!.whereType<GenerationFailure>(), isEmpty);
      expect(server.postCount, 1);
      final body = jsonDecode(server.bodies.first) as Map;
      expect(body.containsKey('voice'), isFalse);
      expect(body['response_format'], 'mp3');
    } finally {
      ArtifactMaterializer.documentsDirOverride = null;
      await tester.runAsync(() async {
        await server.close();
        await tempDir.delete(recursive: true);
      });
    }
  });

  testWidgets('L10-VOICE-T-CLONE: образец виден и удаляется, уходит в '
      'input_references, voice одновременно отсутствует; кодирование не '
      'зависит от глобального флага активной модели', (tester) async {
    final entry = _entryFromCatalogJson(<String, dynamic>{
      'id': 'test/tts-clone',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text', 'audio'],
        'output_modalities': <String>['speech'],
      },
      'supports_voice_cloning': true,
      'parameters': <String, dynamic>{
        'voice': <String, dynamic>{
          'values': <String>['alpha'],
          'required': true,
        },
      },
    });
    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.supportsVoiceClone, isTrue);

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10_voice_clone'),
    ))!;
    final wav = File('${tempDir.path}/sample.wav');
    final sampleBytes = <int>[0x52, 0x49, 0x46, 0x46, 1, 2, 3, 4, 9, 9];
    await tester.runAsync(() => wav.writeAsBytes(sampleBytes));

    final server = (await _real(tester, _VoiceServer.start))!;
    try {
      bool removed = false;
      await tester.pumpWidget(
        _composerHost(
          caps,
          attachments: <AttachmentDraft>[AttachmentDraft(file: wav)],
          onRemove: (i) {
            if (i == 0) removed = true;
          },
        ),
      );
      await tester.pump();
      expect(
        find.textContaining('Образец голоса прикреплён'),
        findsOneWidget,
      );
      expect(find.text('Голос: авто'), findsNothing);
      final dynamic strip = tester.widget(find.byType(AttachmentStrip));
      final dynamic cb = strip.onRemove; // ignore: avoid_dynamic_calls
      expect(cb, isNotNull); // ignore: avoid_dynamic_calls
      cb(0); // ignore: avoid_dynamic_calls
      expect(removed, isTrue);

      // Кодирование образца НЕ зависит от глобального флага активной
      // модели: flag == false, а input_audio всё равно собран.
      ChatService.activeModelAcceptsAudioInput = false;
      final content = await tester.runAsync(
        () => AudioVoiceCapabilities.buildUserContentWithAudioSample(
          'Текст голосом с образца',
          <String>[wav.path],
        ),
      );
      expect(ChatService.activeModelAcceptsAudioInput, isFalse);
      final list = content as List;
      final audioParts = list
          .whereType<Map>()
          .where((m) => m['type'] == 'input_audio')
          .toList();
      expect(audioParts, hasLength(1));
      final ia = audioParts.first['input_audio'] as Map;
      expect(ia['data'], base64Encode(sampleBytes));
      expect(ia['format'], 'wav');

      // Даже если глобально выбран голос, при образце поле voice не
      // отправляется (RouterAI: voice и input_references вместе -> 400).
      AudioSelectionStore.voice = 'alpha';
      final params = caps.requestParameters(
        voice: AudioSelectionStore.voice,
        format: 'mp3',
        samplePaths: <String>[wav.path],
      );
      expect(params.containsKey('voice'), isFalse);

      ArtifactMaterializer.documentsDirOverride = tempDir.path;
      final events = await _real(
        tester,
        () => _generateSpeech(
          server: server,
          model: entry.id,
          apiKey: 'key-clone',
          content: content,
          parameters: params,
        ),
      );

      expect(events!.whereType<GenerationFailure>(), isEmpty);
      expect(server.postCount, 1);
      final body = jsonDecode(server.bodies.first) as Map;
      expect(body.containsKey('voice'), isFalse);
      final refs = body['input_references'] as List;
      expect(refs, hasLength(1));
      final ref = refs.first as Map;
      expect(ref['type'], 'input_audio');
      final refAudio = ref['input_audio'] as Map;
      expect(
        refAudio['data'],
        'data:audio/wav;base64,${base64Encode(sampleBytes)}',
      );
    } finally {
      ArtifactMaterializer.documentsDirOverride = null;
      await tester.runAsync(() async {
        await server.close();
        await tempDir.delete(recursive: true);
      });
    }
  });

  testWidgets('L10-VOICE-T-GROK: grok и подтверждённый eve — путь сохраняется, '
      'повтор использует исходный снимок выбора, а не текущий выбор',
      (tester) async {
    final entry = _entryFromCatalogJson(<String, dynamic>{
      'id': 'x-ai/grok-voice-tts-1.0',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
      'supported_voices': <String>['eve'],
    });
    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.voices, <String>['eve']);
    expect(caps.requirement, AudioVoiceRequirement.required);

    await tester.pumpWidget(_composerHost(caps));
    await tester.pump();
    expect(find.text('Голос: авто'), findsNothing);
    // L14: параметры озвучки раскрываются нажатием.
    await tester.tap(find.text('Выбрать голос'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('eve'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(AudioSelectionStore.voice, 'eve');

    // Снимок исходного выбора (как его сохраняет GenerationSnapshot).
    final saved = caps.requestParameters(
      voice: AudioSelectionStore.voice,
      format: 'mp3',
    );

    // Пользователь переключился на другую модель/выбор — глобальная
    // сессия изменена, но повтор идёт по снимку.
    AudioSelectionStore.voice = 'other-model-voice';
    AudioSelectionStore.responseFormat = 'pcm';

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('l10_voice_grok'),
    ))!;
    final server = (await _real(tester, _VoiceServer.start))!;
    try {
      ArtifactMaterializer.documentsDirOverride = tempDir.path;
      final first = await _real(
        tester,
        () => _generateSpeech(
          server: server,
          model: entry.id,
          apiKey: 'key-grok',
          content: 'Привет от grok',
          parameters: saved,
        ),
      );
      expect(first!.whereType<GenerationFailure>(), isEmpty);
      expect(server.postCount, 1);

      // Повтор (явный повтор из снимка) — снова исходные eve и mp3.
      final retry = await _real(
        tester,
        () => _generateSpeech(
          server: server,
          model: entry.id,
          apiKey: 'key-grok',
          content: 'Привет от grok',
          parameters: saved,
        ),
      );
      expect(retry!.whereType<GenerationFailure>(), isEmpty);
      expect(server.postCount, 2);

      for (final raw in server.bodies) {
        final body = jsonDecode(raw) as Map;
        expect(body['voice'], 'eve');
        expect(body['response_format'], 'mp3');
        expect(body['voice'], isNot('other-model-voice'));
      }
      expect(server.authHeaders, everyElement('Bearer key-grok'));
    } finally {
      ArtifactMaterializer.documentsDirOverride = null;
      await tester.runAsync(() async {
        await server.close();
        await tempDir.delete(recursive: true);
      });
    }
  });
}
