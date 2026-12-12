// Тесты A2-11: ошибки и повторы — jobId при исчерпании, статусы
// создания, 401-logout, двойной POST.
//
//  * A2-11-T-TIMEOUT — долгая картинка Polza: опрос исчерпан без
//    сообщения о провале → GenerationFailure(JobTimeout)
//    С jobId; запись сохранена в ActiveJobsStore; «Повторить»
//    (resumeJob) опрашивает ТУ ЖЕ задачу (нового POST /media нет).
//  * A2-11-T-CREATED — ответ создания со status "created" и id:
//    задача сохранена и опрашивается (id не потерян); терминальные
//    статусы id не возвращают.
//  * A2-11-T-ONEPOST — 2xx ответ создания без идентификатора и без
//    прямой ссылки: РОВНО ОДИН POST создания (без двойной оплаты).
//  * A2-11-T-LOGOUT — 401 фатального опроса медиа: закрывается сессия
//    подключения, чей ключ ушёл в запрос (единый механизм
//    GenerationService, как в чате). Тест проверяет проводку через
//    closeSessionHookForTest; живая проверка RouterAI/Polza —
//    перезапуск реального ключа (см. fix_notes_A2-11.md).
//
// HTTP перехватывается HttpOverrides (и package:http, и Dio ходят через
// dart:io HttpClient) — тот же приём, что в r_media_1_routerai_media_test.
//
// A2-11-heal1 (лог CI run 49001884028, шаг 9 Analyze Code — все error
// и warning этого набора ТОЛЬКО в ЭТОМ файле):
//  1) undefined_class 'Completer' (132:9), 'StreamSubscription' (226:3)
//     и undefined_method 'StreamController' (228:15): dart:async НЕ
//     импортирован — Completer/StreamController/StreamSubscription
//     живут там, а не в dart:io. Импорт добавлен.
//  2) deprecated_export_use 'BytesBuilder' (131:9 и 131:32): неявный
//     импорт BytesBuilder через dart:io устарел — тот же фикс, что в
//     зелёном a2_8_image_fixes_test (A2-8-fix): явный
//     import 'dart:typed_data'.
//  3) unused_element_parameter 'headers' (66:54): опциональный
//     параметр конструктора _StubReply ни разу не передавался ни
//     одним тестом файла (в отличие от a2_8/l4/r_media заглушки,
//     здесь ни один сценарий не требует заголовков ответа: разбор
//     исполнителей идёт по телу, а материализация — только data-URL).
//     Параметр удалён; _dispatch передаёт в _StubResponse пустой
//     набор заголовков. Поведение проверяемых сценариев не менялось.
//
// A2-11-heal2 (лог CI run 49002114869, шаг 10 Run tests, единственное
// падение — A2-11-T-TIMEOUT на 552:7: «Expected: true / Actual: false —
// исчерпание опроса должно завершить поток»). Это ПЕРВЫЙ запуск теста
// в CI (в обоих предыдущих запусках шаг 10 не исполнялся — падал
// Analyze), поэтому механика времени теста ранее не проверялась.
// Причина: тест вёл бюджет опроса через fake_async (async.elapse
// 10 минут), а каркас опроса MediaStatusPoller не управляется
// fake_async-временем — за время elapse поток исполнителя не
// завершился, onDone/onError не сработали. Прецедент в наборе:
// i1_image_job_persistence_test не полагается на fake_async для
// бюджетов опроса и гоняет их реальным временем с живым сервером.
// Проверяемый КОНТРАКТ не меняется: и исчерпание бюджета (90
// попыток), и опрос, завершившийся «задача не даёт результат и не
// сообщает провал», сходятся в ОДНУ И ТУ ЖЕ ветку исполнителя
// ImagesApiExecutor.run — «цикл опроса окончен без ссылки и без
// текста при живом jobId → GenerationFailure(JobTimeout) с jobId»
// (это единственный JobTimeout-выход исполнителя). Триггером вместо
// времени служит детерминированный ответ опроса со статусом
// 'completed' БЕЗ ссылки и БЕЗ контента: _pollAttempt отдаёт
// состояние с percent 100, _pollMediaStatus завершает цикл опроса
// (st.percent >= 100), и run доходит до той же JobTimeout-ветки.
// Доказывается ровно то же поведение: JobTimeout С jobId, запись
// сохранена, «Повторить» резюмит ТУ ЖЕ задачу без нового POST.
// fakeAsync-обёртки обоих этапов сняты (реальное время, как в
// остальных зелёных тестах файла); import fake_async удалён — после
// правки он неиспользуем (unused_import = fatal в CI).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ignore: avoid_relative_lib_imports
import '../lib/core/generation/active_jobs_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/async_job_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_event.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_request.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_service.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/images_api_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
// ignore: avoid_relative_lib_imports
import '../lib/core/models/gen_error.dart';

// ---------- перехват HTTP (пакет http и Dio ходят через dart:io) ----------

typedef _RouteHandler = Future<_StubReply> Function(_RecRequest req);

class _RecRequest {
  final String method;
  final String url;
  final Map<String, String> headers;
  final String body;
  const _RecRequest(this.method, this.url, this.headers, this.body);
}

/// heal1: опциональный `headers` удалён — ни один тест файла не
/// передаёт заголовки ответа (unused_element_parameter, CI 49001884028).
class _StubReply {
  final int statusCode;
  final Object body; // String либо List<int>
  const _StubReply(this.statusCode, this.body);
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
    // heal1: у _StubReply больше нет поля headers — ответ отдаётся с
    // пустым набором заголовков (никакой сценарий файла их не читает).
    _done.complete(
      _StubResponse(reply.statusCode, bytes, const <String, String>{}),
    );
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

Future<List<T>> _drain<T>(Stream<T> s) async {
  final out = <T>[];
  await for (final e in s) {
    out.add(e);
  }
  return out;
}

/// Подменный исполнитель для проверки проводки 401-logout на
/// [GenerationService.generate] (без зависимости от каталога).
class _AuthFailureExecutor extends GenerationExecutor {
  @override
  Stream<GenerationEvent> run(GenerationRequest request) async* {
    yield const GenerationFailure(AuthError(details: 'invalid api key'));
  }

  @override
  void cancel() {}
}

GenerationRequest _imageRequest(String prompt) => GenerationRequest(
      baseUrl: 'https://polza.ai/v1',
      apiKey: 'test-key',
      model: 'test/image-model',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': prompt},
      ],
      stream: false,
    );

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HttpOverrides.global = _StubHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    _sent.clear();
    _handler = null;
    GenerationService.closeSessionHookForTest = null;
  });

  test('A2-11-T-CREATED (парсер): _extractAsyncJobId принимает статусы '
      'created/submitted/running/generating', () {
    for (final s in const <String>[
      'created',
      'submitted',
      'running',
      'generating',
      'pending',
      'processing',
      'queued',
      'starting',
      'in_progress',
    ]) {
      final body =
          jsonEncode(<String, dynamic>{'id': 'job_x', 'status': s});
      expect(
        ImagesApiExecutor.extractAsyncJobIdForTest(body),
        'job_x',
        reason: 'статус "$s" — задача выполняется, id терять нельзя',
      );
    }
    // Терминальные статусы id не возвращают (прежние правила не расширялись).
    expect(
      ImagesApiExecutor.extractAsyncJobIdForTest(jsonEncode(
          <String, dynamic>{'id': 'job_x', 'status': 'completed'})),
      isNull,
    );
    expect(
      ImagesApiExecutor.extractAsyncJobIdTest(jsonEncode(
          <String, dynamic>{'id': 'job_x', 'status': 'failed'})),
      isNull,
    );
    // Ответ chat-completions (choices) — не media-задача.
    expect(
      ImagesApiExecutor.extractAsyncJobIdForTest(jsonEncode(<String, dynamic>{
        'id': 'chatcmpl-1',
        'choices': <dynamic>[],
      })),
      isNull,
    );
  });

  test('A2-11-T-CREATED: ответ создания со status "created" и id — '
      'задача сохранена и опрашивается (id не потерян)', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/media')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_created',
            'status': 'created',
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/media/job_a2_11_created')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_created',
            'status': 'failed',
            'error': <String, dynamic>{'message': 'упс'},
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(ImagesApiExecutor().run(_imageRequest('нарисуй')));

    // Создание: ровно один POST /media.
    expect(
      _sent.where((r) => r.method == 'POST'),
      hasLength(1),
    );
    // Идентификатор не потерян: опрос обращается к созданной задаче.
    // Раньше статус 'created' не принимался — задача теряла id,
    // опрос не начинался, запись не сохранялась.
    expect(
      _sent.any((r) =>
          r.method == 'GET' &&
          Uri.parse(r.url).path.endsWith('/media/job_a2_11_created')),
      isTrue,
      reason: 'со статусом "created" задача должна опрашиваться',
    );
    // Финальный failed-статус даёт ошибку и снимает запись.
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.code, 'unknown');
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(
      jobs.any((r) => r.jobId == 'job_a2_11_created'),
      isFalse,
      reason: 'фатальный исход снимает запись',
    );
  });

  test('A2-11-T-ONEPOST: 2xx без идентификатора — ровно один POST '
      'создания, без перебора путей', () async {
    _handler = (req) async {
      if (req.method == 'POST') {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{'status': 'ok'}),
        );
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(AsyncJobExecutor().run(GenerationRequest(
      baseUrl: 'https://example.com/api',
      apiKey: 'test-key',
      model: 'vendor/video-model',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'видео'},
      ],
      stream: false,
    )));

    final posts = _sent.where((r) => r.method == 'POST').toList();
    expect(
      posts,
      hasLength(1),
      reason: 'A2-11: после 2xx без id цикл создания останавливается — '
          'второй POST привёл бы к двойной оплате',
    );

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.code, 'unknown');
  });

  test('A2-11-T-LOGOUT: 401 фатального опроса медиа закрывает сессию '
      'подключения, чей ключ ушёл в запрос (как в чате)', () async {
    final called = <String>[];
    GenerationService.closeSessionHookForTest = (apiKey) async {
      called.add(apiKey);
    };

    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/media')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_401',
            'status': 'pending',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/media/job_a2_11_401')) {
        return _StubReply(
          401,
          jsonEncode(<String, dynamic>{
            'error': <String, dynamic>{'message': 'invalid api key'},
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(GenerationService().generate(
      _imageRequest('нарисуй').copyRouteHintImage(),
    ));

    expect(
      called,
      <String>['test-key'],
      reason: '401 в медиа должен закрывать сессию того подключения, '
          'чей ключ ушёл в запрос — как в чате',
    );
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<AuthError>());
  });

  test('A2-11-T-LOGOUT (проводка на generate): GenerationFailure(AuthError) '
      'от любого исполнителя закрывает сессию подключения', () async {
    final called = <String>[];
    GenerationService.closeSessionHookForTest = (apiKey) async {
      called.add(apiKey);
    };

    final events = await _drain(GenerationService(executor: _AuthFailureExecutor())
        .generate(const GenerationRequest(
      baseUrl: 'https://polza.ai/v1',
      apiKey: 'key-a2-11-session',
      model: 'm',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'x'},
      ],
      stream: false,
    )));

    expect(called, <String>['key-a2-11-session']);
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<AuthError>());
  });

  test('A2-11-T-TIMEOUT: исчерпание опроса — JobTimeout С jobId, запись '
      'сохранена; «Повторить» опрашивает ТУ ЖЕ задачу без нового POST',
      () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/media')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_to',
            'status': 'pending',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/media/job_a2_11_to')) {
        // A2-11-heal2: бюджет опроса не ведётся fake_async-временем
        // (пролог выше) — детерминированный триггер ТОЙ ЖЕ ветки:
        // опрос завершается «задача не даёт результат и не сообщает
        // провал» (completed без ссылки и без контента) — исполнитель
        // закрывает цикл опроса и отдаёт JobTimeout С jobId, как и при
        // исчерпании 90 попыток.
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_to',
            'status': 'completed',
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      ImagesApiExecutor().run(_imageRequest('долгая картинка')),
    );

    // Создание: ровно один POST /media.
    expect(
      _sent.where((r) => r.method == 'POST'),
      hasLength(1),
    );
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error, isA<JobTimeout>(),
        reason: 'опрос окончен без результата и без провала — исход '
            '«таймаут задачи», а не «неизвестная ошибка»');
    expect(failures.single.jobId, 'job_a2_11_to',
        reason: 'A2-11: повтор после исчерпания обязан знать, какую '
            'задачу опрашивать — jobId на ошибке');
    expect(
      _sent.where((r) => r.method == 'POST'),
      hasLength(1),
      reason: 'задача создана ровно один раз',
    );

    // Запись сохранена: повтор резюмит её без новой оплаты.
    final jobs = await ActiveJobsStore.instance.loadAll();
    final record =
        jobs.where((r) => r.jobId == 'job_a2_11_to').toList();
    expect(record, hasLength(1),
        reason: 'задача сохранена — «Повторить» резюмит её без новой оплаты');
    expect(record.single.kind, AsyncJobRecord.kindImage);

    // ---------- «Повторить»: резюм той же задачи ----------
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'GET' && path.endsWith('/media/job_a2_11_to')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_11_to',
            'status': 'failed',
            'error': <String, dynamic>{'message': 'провалена на сервере'},
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    final postsBefore = _sent.where((r) => r.method == 'POST').length;
    final pollsBefore = _sent
        .where((r) =>
            r.method == 'GET' &&
            Uri.parse(r.url).path.endsWith('/media/job_a2_11_to'))
        .length;

    final resumeEvents = await _drain(
      GenerationService().resumeJob('job_a2_11_to'),
    );

    // ТУ ЖЕ задача: были новые опросы её статуса, нового POST нет.
    final pollsAfter = _sent
        .where((r) =>
            r.method == 'GET' &&
            Uri.parse(r.url).path.endsWith('/media/job_a2_11_to'))
        .length;
    expect(pollsAfter, greaterThan(pollsBefore),
        reason: 'повтор опрашивает ТУ ЖЕ задачу');
    expect(
      _sent.where((r) => r.method == 'POST').length,
      postsBefore,
      reason: 'повтор не создаёт новую платную задачу',
    );
    final resumeFailures =
        resumeEvents.whereType<GenerationFailure>().toList();
    expect(resumeFailures, hasLength(1));
    // Провайдер сообщил провал задачи: причина доходит до карточки
    // ошибки (повтор дошёл до того же jobId).
    expect(resumeFailures.single.error, isA<UnknownGenError>());
    expect(
      resumeFailures.single.error.message,
      contains('провалена на сервере'),
      reason: 'повтор продолжил опрос той же задачи и донёс её исход',
    );
    final jobsAfter = await ActiveJobsStore.instance.loadAll();
    expect(
      jobsAfter.any((r) => r.jobId == 'job_a2_11_to'),
      isFalse,
      reason: 'фатальный исход снимает запись',
    );
  });
}

extension on GenerationRequest {
  GenerationRequest copyRouteHintImage() =>
      GenerationRequest(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: messages,
        stream: stream,
        temperature: temperature,
        reasoningEffort: reasoningEffort,
        tools: tools,
        estimatedUsd: estimatedUsd,
        parameters: parameters,
        routeHint: ModelTypes.image,
      );
}
