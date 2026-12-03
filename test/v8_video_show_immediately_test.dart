// Тесты V8-video-show-immediately.
//
// Проверяют живой путь AsyncJobExecutor при completed:
//  1) GenCompleted с remoteUrl приходит СРАЗУ, не дожидаясь скачивания
//     файла (видео видно и играется по ссылке; PendingPart снята,
//     100% не висит);
//  2) файл докачивается фоном и доносится MediaLocalReady с локальным
//     путём; ArtifactRepository (источник галереи) видит локальный путь;
//  3) при сбое скачивания видео остаётся по ссылке, ошибки нет,
//     запись задачи удалена (jobId из снимка очищается чатом);
//  4) POST /media — один вызов, опрос — один, запись ActiveJobsStore
//     удалена, стоимость в GenCompleted не null;
//  5) handleRestoredJobEvent подменяет VideoPart.fromUrl на VideoPart
//     из локального файла в ТОЙ ЖЕ части (без дублей) и очищает jobId
//     в снимке.
//
// V8-video-show-immediately-heal2 (лог CI run 47138117206, шаг Run tests):
// единственное падение — V8-T-SWAP-TO-LOCAL по 20-секундному таймауту
// ожидания MediaLocalReady. Причина: mock path_provider различал только
// методы 'getApplicationDocumentsPath' и 'getPath', а установленный в
// проекте path_provider запрашивает метод 'getApplicationDocumentsDirectory'
// (доказательство — MissingPluginException «No implementation found for
// method getApplicationDocumentsDirectory on channel
// plugins.flutter.io/path_provider» из живого лога). Для него заглушка
// возвращала null, getApplicationDocumentsDirectory бросал
// MissingPlatformDirectoryException (виден в логе в стеке
// ArtifactMaterializer.materializeVideo), скачивание возвращало null,
// MediaLocalReady не приходил — тест падал по таймауту. Теперь заглушка
// отвечает каталогом документов на ЛЮБОЙ метод канала path_provider —
// тот же паттерн, что в зелёном f1_seedance_restore_test.dart. Логика
// тестов не менялась.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/generation/active_jobs_store.dart';
import 'package:gentech_chat/core/generation/async_job_executor.dart';
import 'package:gentech_chat/core/generation/artifact_repository.dart';
import 'package:gentech_chat/core/generation/generation_event.dart';
import 'package:gentech_chat/core/generation/generation_request.dart';
import 'package:gentech_chat/core/generation/model_type_override_store.dart';
import 'package:gentech_chat/core/models/artifact.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/screens/chat_screen.dart';

/// Гарантирует стандартный HTTP-клиент, даже если где-то раньше был
/// установлен глобальный HttpOverrides (как в f1/i1 тестах).
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

/// Подменяет path_provider: локальный каталог документов для теста
/// (материализация видео и регистрация артефактов).
///
/// heal2: отвечает на ЛЮБОЙ метод канала — установленный в проекте
/// path_provider вызывает 'getApplicationDocumentsDirectory' (см. шапку
/// файла), фильтр по двум именам возвращал для него null и ронял
/// материализацию видео.
void _mockPathProvider(String docsPath) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async => docsPath);
}

/// Локальный медиа-сервер: создаёт задачу, сразу отдаёт completed,
/// а файл видео отдаёт только когда тест откроет гейт — моделируя
/// «медленный сервер» (скачивание ещё идёт).
class _V8MediaServer {
  HttpServer? _server;
  int createCalls = 0;
  int pollCalls = 0;
  bool fileRequested = false;
  bool fileShouldFail = false;
  Completer<void> _fileGate = Completer<void>();

  void openFileGate() {
    if (!_fileGate.isCompleted) _fileGate.complete();
  }

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start(String jobId) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((req) async {
      try {
        await _handle(req, jobId);
      } catch (_) {
        // Тест мог завершиться раньше — соединение закрывается само.
      }
    });
  }

  Future<void> _handle(HttpRequest req, String jobId) async {
    final path = req.uri.path;
    if (req.method == 'POST' &&
        (path == '/media' || path == '/v1/media')) {
      createCalls++;
      await req.drain<void>();
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'id': jobId,
        'status': 'processing',
      }));
      await req.response.close();
      return;
    }
    if (req.method == 'GET' && path == '/media/$jobId') {
      pollCalls++;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'status': 'completed',
        'data': <String, dynamic>{
          'url': '$baseUrl/files/v8video.mp4',
        },
        'usage': <String, dynamic>{
          'prompt_tokens': 10,
          'completion_tokens': 20,
          'input_tokens': 10,
          'output_tokens': 20,
          'total_tokens': 30,
          'cost': 0.5,
          'cost_rub': 0.5,
        },
      }));
      await req.response.close();
      return;
    }
    if (req.method == 'GET' && path == '/files/v8video.mp4') {
      fileRequested = true;
      if (fileShouldFail) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      await _fileGate.future;
      req.response.headers.contentType = ContentType.parse('video/mp4');
      await req.response.addStream(
        Stream<List<int>>.fromIterable(<Uint8List>[
          Uint8List.fromList(<int>[
            // mp4-магия: 'ftyp' на смещении 4 (ArtifactMaterializer).
            0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32,
          ]),
        ]),
      );
      await req.response.close();
      return;
    }
    req.response.statusCode = 404;
    await req.response.close();
  }

  Future<void> stop() async {
    await _server?.close(force: true);
  }
}

/// Сбор событий исполнителя с точками завершения ожидания.
class _EventCollector {
  final List<GenerationEvent> events = <GenerationEvent>[];
  final Completer<GenCompleted> completed = Completer<GenCompleted>();
  final Completer<MediaLocalReady> localReady = Completer<MediaLocalReady>();
  final Completer<void> done = Completer<void>();

  /// Подписка удерживается до конца теста, чтобы поток событий не был
  /// собран сборщиком мусора раньше завершения ожиданий. Отдельного
  /// cancel() нет — поток одноразовый и закрывается сам (onDone).
  // ignore: unused_field
  StreamSubscription<GenerationEvent>? _sub;

  void listen(Stream<GenerationEvent> stream) {
    _sub = stream.listen((ev) {
      events.add(ev);
      if (ev is GenCompleted && !completed.isCompleted) {
        completed.complete(ev);
      }
      if (ev is MediaLocalReady && !localReady.isCompleted) {
        localReady.complete(ev);
      }
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
    });
  }
}

/// Подготовка окружения executor-тестов: биндинг, mock-префы,
/// стандартный HTTP-клиент, mock path_provider с временным каталогом.
Future<Directory> _startExecutorTest() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});
  HttpOverrides.global = _RealHttpOverrides();
  final docs = await Directory.systemTemp.createTemp('v8docs');
  _mockPathProvider(docs.path);
  return docs;
}

GenerationRequest _request(String baseUrl) => GenerationRequest(
      baseUrl: baseUrl,
      apiKey: 'test-key',
      model: 'test-video-model',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'нарисуй кота'},
      ],
      stream: false,
      routeHint: ModelTypes.video,
    );

Future<void> _cleanup(Directory docs, _V8MediaServer server) async {
  await server.stop();
  try {
    await docs.delete(recursive: true);
  } catch (_) {
    // Файл мог быть занят — не критично для теста.
  }
}

void main() {
  tearDown(() {
    HttpOverrides.global = null;
  });

  test('V8-T-SHOWS-AT-ONCE: GenCompleted по ссылке до завершения скачивания',
      () async {
    final docs = await _startExecutorTest();
    final server = _V8MediaServer();
    const jobId = 'v8job-show';
    await server.start(jobId);
    final collector = _EventCollector();

    final executor = AsyncJobExecutor();
    collector.listen(executor.run(_request(server.baseUrl)));

    final completed = await collector.completed.future
        .timeout(const Duration(seconds: 20));

    // Дождаться фактического старта скачивания: сервер уже получил
    // запрос файла, но гейт закрыт — скачивание ещё идёт.
    for (var i = 0; i < 200 && !server.fileRequested; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(server.fileRequested, isTrue,
        reason: 'скачивание должно быть в разгаре, пока видео уже показано');

    // Видео показано по ссылке ДО завершения скачивания: remoteUrl есть,
    // локального пути ещё нет.
    expect(completed.jobId, jobId);
    expect(completed.remoteUrl, isNotEmpty);
    expect(completed.localPath, isEmpty);

    // PendingPart снята: после GenCompleted нет новых GenProgress
    // («100% не висит» — карточка заменена видео).
    final completedIdx = collector.events.indexOf(completed);
    final progressAfterCompleted = collector.events
        .skip(completedIdx + 1)
        .whereType<GenProgress>()
        .length;
    expect(progressAfterCompleted, 0);

    // Ошибок нет.
    expect(collector.events.whereType<GenerationFailure>(), isEmpty);

    server.openFileGate();
    await collector.done.future.timeout(const Duration(seconds: 30));
    await _cleanup(docs, server);
  });

  test('V8-T-SWAP-TO-LOCAL: локальный путь донесён MediaLocalReady',
      () async {
    final docs = await _startExecutorTest();
    final server = _V8MediaServer();
    const jobId = 'v8job-swap';
    await server.start(jobId);
    server.openFileGate();
    final collector = _EventCollector();

    final executor = AsyncJobExecutor();
    collector.listen(executor.run(_request(server.baseUrl)));

    final ready =
        await collector.localReady.future.timeout(const Duration(seconds: 20));
    expect(ready.jobId, jobId);
    expect(ready.remoteUrl, isNotEmpty);
    expect(ready.localPath, isNotEmpty);
    expect(File(ready.localPath).existsSync(), isTrue);

    // Галерея (ArtifactRepository — её источник) видит элемент видео
    // с локальным путём.
    final videos = ArtifactRepository.instance.byKind(Artifact.kindVideo);
    expect(
      videos.any((a) => a.localPath == ready.localPath),
      isTrue,
      reason: 'галерея должна видеть локальный путь скачанного видео',
    );

    // GenCompleted — ровно один (без дублей).
    expect(
      collector.events.whereType<GenCompleted>().length,
      1,
    );

    await collector.done.future.timeout(const Duration(seconds: 10));
    await _cleanup(docs, server);
  });

  test('V8-T-FAIL-KEEPS-REMOTE: сбой скачивания оставляет видео по ссылке',
      () async {
    final docs = await _startExecutorTest();
    final server = _V8MediaServer();
    const jobId = 'v8job-fail';
    await server.start(jobId);
    server.fileShouldFail = true;
    final collector = _EventCollector();

    final executor = AsyncJobExecutor();
    collector.listen(executor.run(_request(server.baseUrl)));

    await collector.done.future.timeout(const Duration(seconds: 30));

    // Ошибки нет, MediaLocalReady нет: видео остаётся играемым по ссылке.
    expect(collector.events.whereType<MediaLocalReady>(), isEmpty);
    expect(collector.events.whereType<GenerationFailure>(), isEmpty);
    final completed = collector.events.whereType<GenCompleted>().toList();
    expect(completed.length, 1);
    expect(completed.first.remoteUrl, isNotEmpty);
    expect(completed.first.localPath, isEmpty);

    // Запись задачи удалена из ActiveJobsStore — задача завершена,
    // чат очистит jobId из снимка (задача не «Повторяется»).
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.where((j) => j.jobId == jobId), isEmpty);
    await _cleanup(docs, server);
  });

  test('V8-T-NO-DOUBLE: один POST, один опрос, запись удалена, стоимость есть',
      () async {
    final docs = await _startExecutorTest();
    final server = _V8MediaServer();
    const jobId = 'v8job-nodouble';
    await server.start(jobId);
    server.openFileGate();
    final collector = _EventCollector();

    final executor = AsyncJobExecutor();
    collector.listen(executor.run(_request(server.baseUrl)));

    await collector.done.future.timeout(const Duration(seconds: 30));

    // POST /v1/media — ровно 1 вызов (вторая задача не создавалась).
    expect(server.createCalls, 1);
    // Поллер — 1 попытка (сервер сразу отдал completed).
    expect(server.pollCalls, 1);
    // GenCompleted — ровно 1, стоимость не null.
    final completed = collector.events.whereType<GenCompleted>().toList();
    expect(completed.length, 1);
    expect(completed.first.cost, isNotNull);
    // Запись ActiveJobsStore удалена (фоновое скачивание её не держит).
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.where((j) => j.jobId == jobId), isEmpty);
    await _cleanup(docs, server);
  });

  test(
      'V8-T-SWAP-TO-LOCAL (чат): handleRestoredJobEvent меняет url на path '
      'и очищает jobId снимка', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final chat = store.createChat();
    final snap = GenerationSnapshot(
      route: ModelTypes.video,
      modelId: 'seedance-1',
      connectionId: 'conn-1',
      connectionBaseUrl: 'https://api.example.com',
      prompt: 'видео кота',
      typeOverride: null,
      parameters: <String, dynamic>{},
    );
    snap.jobId = 'v8job-chat';
    chat.messages.add(ChatMessage(
      id: 'u1',
      role: 'user',
      content: 'видео кота',
      generationSnapshot: snap,
    ));
    final reply = ChatMessage(id: 'a1', role: 'assistant');
    reply.parts.add(PendingPart(
      name: 'Генерация видео',
      jobId: 'v8job-chat',
      indeterminate: true,
    ));
    chat.messages.add(reply);

    const remote = 'https://cdn.example.com/v8video.mp4';
    await handleRestoredJobEvent(GenCompleted(
      jobId: 'v8job-chat',
      remoteUrl: remote,
      cost: MessageCost(cost: 1.5, currency: 'RUB'),
    ));

    // Видео появилось по ссылке сразу: карточки ожидания нет,
    // VideoPart есть, jobId из снимка очищен.
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    expect(reply.parts.whereType<VideoPart>(), hasLength(1));
    expect(snap.jobId, isEmpty);
    // До подмены сериализация содержит удалённую ссылку.
    expect(jsonEncode(reply.toJson()), contains(remote));

    await handleRestoredJobEvent(MediaLocalReady(
      jobId: 'v8job-chat',
      localPath: '/tmp/v8/local.mp4',
      remoteUrl: remote,
      cost: MessageCost(cost: 1.5, currency: 'RUB'),
    ));

    // Та же часть стала VideoPart из локального файла; дублей нет,
    // карточки ожидания по-прежнему нет.
    expect(reply.parts.whereType<VideoPart>(), hasLength(1));
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    final raw = jsonEncode(reply.toJson());
    expect(raw, contains('/tmp/v8/local.mp4'));
    expect(raw, isNot(contains(remote)));
  });
}
