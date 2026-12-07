// Тесты L4-routerai-image-restore: синхронный запрос картинки RouterAI
// (POST /images — без jobId провайдера и поллинга) не исчезает молча
// при убийстве приложения.
//
// Полный путь (UI -> сервис -> исполнитель -> API -> ответ -> UI):
//  1) ImagesApiExecutor ДО отправки POST /images сохраняет in-flight
//     запись (kind 'image_sync', локальный идентификатор 'imgsync-...')
//     в ActiveJobsStore (Storage-слой) и отдаёт GenProgress с этим
//     идентификатором — карточка ожидания и снимок запроса привязы
//     ваются и сохраняются в чате;
//  2) L4-T-RESTORE: «убийство» (реестр исполнителей очищен, запись в
//     SharedPreferences) + «перезапуск» (restoreInterruptedSyncImages +
//     restorePendingJobs) — карточка НЕ исчезла, помечена «Генерация
//     прервана», новый POST НЕ отправляется (L4-T-NO-SILENT-RESEND);
//  3) L4-T-RETRY: явный «Повторить» (resumePendingJobById -> переад
//     ресация на retryInterruptedSyncImage) отправляет РОВНО ОДИН новый
//     POST /images, при успехе карточка заменяется ImagePart, запись
//     стирается, повторный тап не создаёт второй запрос;
//  4) L4-T-STALE: устаревшая (> 24 ч) запись выбрасывается, а не
//     воскрешается;
//  5) L4-T-ERASE-ON-ERROR: ошибка синхронного запроса стирает in-flight
//     запись — повтор честно создаёт новую генерацию;
//  6) L4-T-POLZA-UNTOUCHED: путь Polza не тронут — запись kind 'image'
//     возобновляется опросом GET /media/{id} БЕЗ нового POST /v1/media
//     (без новой оплаты).
//
// HTTP перехвачен HttpOverrides (и Dio, и ArtifactMaterializer ходят
// через dart:io HttpClient). Материализация data-URL пишет файл через
// path_provider — канал замокан на временную директорию.
//
// L4-fix-build-heal1 (лог CI run 47928597337, шаг 10 Run tests, строка
// 448: «Expected: <1> / Actual: <0> — исходный запрос отправлен один
// раз»): утверждение проверялось СРАЗУ после первого GenProgress с
// 'imgsync-...'. По замыслу L4 in-flight запись и GenProgress даёт
// исполнитель ДО отправки POST — после выдачи события он продолжает
// запрос, и dispatch POST к моменту первой проверки мог ещё не
// завершиться: микротаск-цепочки исполнителя (translateWithCatalog,
// dio.post -> close -> _dispatch) и проверок теста гонятся в одном
// event loop, порядок завершения не гарантирован (у R-MEDIA-1 того же
// пути этой гонки нет — поток дренируется до конца перед проверкой).
// Проверка теперь ждёт появления запроса с ограничением по времени
// (_pumpUntil) и ПОСЛЕ этого утверждает РОВНО ОДИН — сила утверждения
// не ослаблена: проверка «перезапуск не переотправляет» ниже по-прежнему
// требует того же счётчика (== 1 после «перезапуска»).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ignore: avoid_relative_lib_imports
import '../lib/core/generation/active_jobs_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_event.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_request.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_service.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/images_api_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/model_type_override_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/models/chat.dart';
// ignore: avoid_relative_lib_imports
import '../lib/models/chat_message.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/models/message_part.dart';
// ignore: avoid_relative_lib_imports
import '../lib/app_state.dart' show store;
// ignore: avoid_relative_lib_imports
import '../lib/screens/chat_screen.dart';

// ---------- перехват HTTP (Dio и package:http ходят через dart:io) ----------

typedef _RouteHandler = Future<_StubReply> Function(_RecRequest req);

class _RecRequest {
  final String method;
  final String url;
  final Map<String, String> headers;
  final String body;
  const _RecRequest(this.method, this.url, this.headers, this.body);
}

class _StubReply {
  final int statusCode;
  final Object body; // String либо List<int>
  final Map<String, String> headers;
  const _StubReply(this.statusCode, this.body, {this.headers = const {}});
}

_RouteHandler? _handler;
final List<_RecRequest> _sent = <_RecRequest>[];

class _StubHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _StubHttpClient();
}

class _StubHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _StubRequest(method, url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final k = name.toLowerCase();
    final existing = values[k];
    values[k] = existing == null ? value.toString() : '$existing, $value';
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  void removeAll(String name) {
    values.remove(name.toLowerCase());
  }

  @override
  void remove(String name, Object value) {
    final k = name.toLowerCase();
    if (values[k] == value) values.remove(k);
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    values.forEach((k, v) => action(k, <String>[v]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubRequest implements HttpClientRequest {
  final String _method;
  final Uri _uri;
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final BytesBuilder _buffer = BytesBuilder();
  final Completer<HttpClientResponse> _done = Completer<HttpClientResponse>();
  bool _dispatched = false;

  _StubRequest(this._method, this._uri);

  Future<HttpClientResponse> _dispatch() async {
    if (_dispatched) return _done.future;
    _dispatched = true;
    final raw = _buffer.takeBytes();
    final body = utf8.decode(raw, allowMalformed: true);
    final rec = _RecRequest(
      _method,
      _uri.toString(),
      Map<String, String>.of(_headers.values),
      body,
    );
    _sent.add(rec);
    final h = _handler;
    _StubReply reply;
    if (h == null) {
      reply = const _StubReply(500, 'no handler');
    } else {
      try {
        reply = await h(rec);
      } catch (e) {
        reply = _StubReply(500, 'handler error: $e');
      }
    }
    final bytes = reply.body is String
        ? utf8.encode(reply.body as String)
        : List<int>.of(reply.body as List<int>);
    _done.complete(_StubResponse(reply.statusCode, bytes, reply.headers));
    return _done.future;
  }

  @override
  HttpHeaders get headers => _headers;
  @override
  String get method => _method;
  @override
  Uri get uri => _uri;

  @override
  void add(List<int> data) => _buffer.add(data);

  @override
  void write(Object? obj) => _buffer.add(utf8.encode(obj.toString()));

  @override
  Future addStream(Stream<List<int>> stream) async {
    await for (final d in stream) {
      _buffer.add(d);
    }
  }

  @override
  Future<HttpClientResponse> close() => _dispatch();

  @override
  Future<HttpClientResponse> get done => _done.future;

  @override
  Future<HttpClientResponse> flush() => _done.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubResponse extends Stream<List<int>> implements HttpClientResponse {
  final int statusCode;
  final _StubHttpHeaders _headers;
  final List<int> _body;

  _StubResponse(this.statusCode, List<int> body, Map<String, String> headers)
      : _body = body,
        _headers = _StubHttpHeaders() {
    headers.forEach((k, v) => _headers.set(k, v));
  }

  @override
  HttpHeaders get headers => _headers;
  @override
  String get reasonPhrase =>
      statusCode >= 200 && statusCode < 300 ? 'OK' : 'Error';
  @override
  int get contentLength => _body.length;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => true;
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> data)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    final c = StreamController<List<int>>();
    c.add(_body);
    c.close();
    return c.stream.listen(onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError ?? false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// ---------- фикстуры ----------

final Uint8List _pngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // подпись PNG
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x8C,
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
]);

Future<List<T>> _drain<T>(Stream<T> s) async {
  final out = <T>[];
  await for (final e in s) {
    out.add(e);
  }
  return out;
}

Future<void> _pumpUntil(bool Function() cond) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!cond()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Условие не выполнено за отведённое время');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Сеет чат с запросом картинки (снимок + карточка ожидания), как это
/// делает _sendImage/_generateImage приложения.
Chat _seedChat({
  required String userId,
  required String replyId,
  required String prompt,
  required String jobId,
  required String pendingName,
}) {
  final snap = GenerationSnapshot(
    route: ModelTypes.image,
    modelId: 'recraft/recraft-v4-pro',
    connectionId: '',
    connectionBaseUrl: 'https://routerai.ru/api/v1',
    prompt: prompt,
    typeOverride: null,
    parameters: const <String, dynamic>{'aspect_ratio': '16:9'},
  );
  if (jobId.isNotEmpty) snap.jobId = jobId;
  final chat = store.createChat();
  chat.messages.add(ChatMessage(
    id: userId,
    role: 'user',
    content: prompt,
    generationSnapshot: snap,
  ));
  chat.messages.add(ChatMessage(
    id: replyId,
    role: 'assistant',
    parts: <MessagePart>[
      PendingPart(name: pendingName, jobId: jobId, indeterminate: true),
    ],
  ));
  store.touch(chat);
  return chat;
}

int _countImagePosts() => _sent
    .where((r) =>
        r.method == 'POST' && Uri.parse(r.url).path.endsWith('/images'))
    .length;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('l4_restore');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HttpOverrides.global = _StubHttpOverrides();
    // Даём глобальным store/настройкам завершить возможную отложенную
    // загрузку из SharedPreferences, прежде чем тесты засеивают состояние.
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() async {
    _sent.clear();
    _handler = null;
    // Чистим хранилище задач между тестами.
    try {
      final jobs = await ActiveJobsStore.instance.loadAll();
      for (final j in jobs) {
        await ActiveJobsStore.instance.remove(j.jobId);
      }
    } catch (_) {}
  });

  test('L4-T-RESTORE + L4-T-NO-SILENT-RESEND: in-flight RouterAI-картинка '
      'переживает убийство — карточка «Генерация прервана», '
      'перезапуск НЕ переотправляет запрос', () async {
    final gate = Completer<void>();
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        await gate.future; // запрос «висит в сети» — процесс будет убит
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
            ],
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    final chat = store.createChat();
    final snap = GenerationSnapshot(
      route: ModelTypes.image,
      modelId: 'recraft/recraft-v4-pro',
      connectionId: '',
      connectionBaseUrl: 'https://routerai.ru/api/v1',
      prompt: 'нарисуй кота',
      typeOverride: null,
      parameters: const <String, dynamic>{'aspect_ratio': '16:9'},
    );
    chat.messages.add(ChatMessage(
      id: 'u_l4_t1',
      role: 'user',
      content: 'нарисуй кота',
      generationSnapshot: snap,
    ));
    final reply = ChatMessage(id: 'a_l4_t1', role: 'assistant');
    chat.messages.add(reply);

    final request = GenerationRequest(
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'нарисуй кота'},
      ],
      stream: false,
      parameters: const <String, dynamic>{'aspect_ratio': '16:9'},
      routeHint: ModelTypes.image,
    );
    final events = <GenerationEvent>[];
    final done = Completer<void>();
    final executor = ImagesApiExecutor();
    final sub = executor.run(request).listen(
          events.add,
          onError: (Object _) {},
          onDone: done.complete,
        );

    // Ждём GenProgress с локальным идентификатором — запрос в полёте.
    await _pumpUntil(
      () => events.any((e) => e is GenProgress && e.jobId.startsWith('imgsync-')),
    );
    final syncId =
        events.whereType<GenProgress>().first.jobId;

    // Приложение привязывает карточку и снимок к идентификатору и
    // сохраняет чат (как _generateImage на GenProgress).
    snap.jobId = syncId;
    reply.parts.add(PendingPart(
      name: 'Создание изображения',
      jobId: syncId,
      indeterminate: true,
    ));
    store.touch(chat);
    await store.save();

    // Запись in-flight сохранена в Storage ДО ответа POST.
    var jobs = await ActiveJobsStore.instance.loadAll();
    final rec = jobs.firstWhere((r) => r.jobId == syncId);
    expect(rec.kind, AsyncJobRecord.kindImageSync);
    expect(rec.model, 'recraft/recraft-v4-pro');
    expect(rec.prompt, 'нарисуй кота');
    expect(rec.baseUrl, 'https://routerai.ru/api/v1');
    expect(rec.apiKey, 'test-key');
    expect(rec.parameters['aspect_ratio'], '16:9');
    // L4-fix-build-heal1: GenProgress привязывает карточку и снимок ДО
    // отправки POST — исполнитель продолжает запрос сразу после выдачи
    // события, и dispatch POST мог ещё не завершиться к моменту
    // проверки (микротаски исполнителя и проверок гонятся в одном
    // event loop). Ждём появления запроса с ограничением по времени —
    // затем утверждаем РОВНО ОДИН (инвариант сохранён: проверка
    // «перезапуск не переотправляет» ниже требует того же счётчика).
    await _pumpUntil(() => _countImagePosts() >= 1);
    expect(_countImagePosts(), 1, reason: 'исходный запрос отправлен один раз');

    // «Убийство»: реестр активных исполнителей умирает вместе с процессом.
    ImagesApiExecutor.resetActiveForTesting();

    // «Перезапуск»: конвертация прерванных запросов + штатное восстанов
    // ление асинхронных задач. Ни одного нового POST.
    await restoreInterruptedSyncImages();
    final restored =
        await GenerationService().restorePendingJobs().toList();
    expect(restored, isEmpty,
        reason: 'restorePendingJobs не возобновляет и не переотправляет '
            'синхронный запрос (kind image_sync)');
    expect(_countImagePosts(), 1,
        reason: 'перезапуск сам по себе НЕ отправляет новый POST /images');

    // Карточка НЕ исчезла: помечена «Генерация прервана» (промпт — в
    // сообщении запроса над карточкой).
    final pendings = reply.parts.whereType<PendingPart>().toList();
    expect(pendings, hasLength(1));
    expect(pendings.single.name, 'Генерация прервана');
    expect(pendings.single.jobId, syncId);

    // Свежая запись осталась — носитель подключения/модели/промпта/
    // параметров для явного «Повторить».
    jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == syncId), isTrue);

    // Завершаем подвешенный исходный запрос, чтобы поток завершился
    // (в реальном приложении вместо этого происходит kill процесса).
    gate.complete();
    try {
      await done.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      // Не влияет на проверяемые утверждения.
    }
    await sub.cancel();
  });

  test('L4-T-RETRY: «Повторить» на прерванной карточке отправляет ровно '
      'один новый POST и при успехе показывает картинку', () async {
    final syncId = 'imgsync_l4_t2';
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImageSync,
      jobId: syncId,
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      prompt: 'нарисуй сову',
      parameters: const <String, dynamic>{'aspect_ratio': '16:9'},
    ));
    final chat = _seedChat(
      userId: 'u_l4_t2',
      replyId: 'a_l4_t2',
      prompt: 'нарисуй сову',
      jobId: syncId,
      pendingName: kInterruptedImagePendingName,
    );

    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
            ],
            'usage': <String, dynamic>{'cost': 3.4},
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    // «Повторить» на карточке — путь кнопки карточки ожидания
    // (resumePendingJobById переадресует на retryInterruptedSyncImage).
    await resumePendingJobById(syncId);

    final posts = _sent
        .where((r) =>
            r.method == 'POST' && Uri.parse(r.url).path.endsWith('/images'))
        .toList();
    expect(posts, hasLength(1), reason: 'ровно один новый запрос');
    final body = jsonDecode(posts.single.body) as Map<String, dynamic>;
    expect(body['model'], 'recraft/recraft-v4-pro');
    expect(body['prompt'], 'нарисуй сову');

    // Карточка заменена картинкой (промпт остался в сообщении запроса).
    final reply = chat.messages[1];
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), hasLength(1));
    expect(reply.errorCode, isEmpty);

    // Снимок запроса очищен: последующий «Повторить запрос» создаст
    // новую генерацию, а не попытается ополлить несуществующий id.
    final snap = chat.messages[0].generationSnapshot;
    expect(snap, isNotNull);
    expect(snap!.jobId, isEmpty);

    // Запись стирается при повторе.
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == syncId), isFalse,
        reason: 'in-flight запись стирается при повторе');

    // Повторный «Повторить» по уже выполненному запросу — без нового POST.
    await resumePendingJobById(syncId);
    expect(_sent.where((r) => r.method == 'POST'), hasLength(1),
        reason: 'повторный тап не создаёт второй запрос');
  });

  test('L4-T-STALE: устаревшая (> 24 ч) in-flight запись выбрасывается, '
      'а не воскрешается', () async {
    final syncId = 'imgsync_l4_t3';
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImageSync,
      jobId: syncId,
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      prompt: 'старый запрос',
      createdAt: DateTime.now().subtract(const Duration(hours: 25)),
    ));
    final chat = _seedChat(
      userId: 'u_l4_t3',
      replyId: 'a_l4_t3',
      prompt: 'старый запрос',
      jobId: syncId,
      pendingName: 'Создание изображения',
    );

    _handler = (req) async => _StubReply(500, '{}');

    await restoreInterruptedSyncImages();

    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == syncId), isFalse,
        reason: 'устаревшая запись выбрасывается, а не воскрешается');
    expect(_sent, isEmpty,
        reason: 'выброс устаревшей записи не отправляет запросов');

    // Карточка доведена до честного терминального состояния.
    final reply = chat.messages[1];
    final pending =
        reply.parts.whereType<PendingPart>().toList();
    expect(pending, hasLength(1));
    expect(pending.single.name, 'Генерация прервана');
  });

  test('L4-T-ERASE-ON-ERROR: ошибка синхронного запроса стирает in-flight '
      'запись — повтор честно создаёт новую генерацию', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        return _StubReply(
          500,
          jsonEncode(<String, dynamic>{
            'error': <String, dynamic>{'message': 'boom'},
          }),
        );
      }
      return _StubReply(404, '{}');
    };
    final request = GenerationRequest(
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'ошибка-тест'},
      ],
      stream: false,
    );
    final events = await _drain(ImagesApiExecutor().run(request));
    expect(events.whereType<GenerationFailure>(), hasLength(1));
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(
      jobs.any((r) => r.kind == AsyncJobRecord.kindImageSync),
      isFalse,
      reason: 'запись in-flight стёрта при ошибке (стирается при ошибке)',
    );
  });

  test('L4-T-POLZA-UNTOUCHED: Polza-задача картинки возобновляется по '
      'jobId без нового POST /v1/media (без новой оплаты)', () async {
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImage,
      jobId: 'polza_job_l4',
      baseUrl: 'https://polza.ai/api/v1',
      apiKey: 'test-key',
      model: 'some-image-model',
      prompt: 'polza restore тест',
    ));

    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'GET' && path.endsWith('/media/polza_job_l4')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'status': 'completed',
            'progress': 100,
            'output': <String>['http://cdn.l4.test/pic.png'],
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/pic.png')) {
        return _StubReply(200, _pngBytes, headers: const {
          'content-type': 'image/png',
        });
      }
      return _StubReply(404, '{}');
    };

    final events =
        await GenerationService().restorePendingJobs().toList();
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.kind, AsyncJobRecord.kindImage);
    expect(completed.single.localPath, isNotEmpty);

    // Ни одного нового POST — задача не пересоздаётся, оплаты нет.
    expect(_sent.where((r) => r.method == 'POST'), isEmpty,
        reason: 'возобновление Polza идёт опросом GET /media/{id}');

    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == 'polza_job_l4'), isFalse,
        reason: 'завершённая задача снята с учёта, как раньше');
  });
}
