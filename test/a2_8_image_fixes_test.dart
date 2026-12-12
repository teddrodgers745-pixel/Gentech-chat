// Тесты A2-8 (картинки): повтор с референсами, пустой ответ, текстовый
// ответ, GIF/HEIC.
//
// Полный путь исполнителя против перехваченного HTTP (HttpOverrides: и
// package:http, и Dio выполняются через dart:io HttpClient):
//  A2-8-T-EMPTY — 200 с {"data": [], "usage": {"cost": 3.4}}: ошибка
//      называет причину (error.message, если прислал) и показывает
//      фактически оплаченную сумму; опрос не начинается;
//  A2-8-T-TEXT — текстовый ответ диалоговой модели (id chatcmpl-…):
//      текст в чате, опрос GET /media/chatcmpl-… не начинается,
//      «Модель не найдена» не приходит;
//  A2-8-T-REFS — повтор прерванного image-to-image переотправляет
//      референсы: запись повтора хранит ЛОКАЛЬНЫЕ ПУТИ ('images_paths'),
//      а не base64; повтор перекодирует пути в data-URI;
//  A2-8-T-GIF — GIF принимается референсом (первый кадр в PNG),
//      HEIC/HEIF честно отклоняются отбором;
//  A2-8-STORAGE — запись повтора никогда не содержит base64 ('images').
//
// A2-8-fix: BytesBuilder импортируется явно из dart:typed_data —
// неявный импорт через dart:io устарел (deprecated_export_use);
// опциональный параметр headers у _StubReply удалён — он ни разу
// не передавался (unused_element_parameter).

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
import '../lib/core/generation/images_api_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/models/attachment_draft.dart';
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
  const _StubReply(this.statusCode, this.body) : headers = const {};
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

/// Минимальный валидный GIF89a 1x1 (чёрный пиксель): GIF-подпись +
/// логический экран + глобальная палитра + дескриптор изображения +
/// LZW-данные + трейлер.
final Uint8List _gifBytes = Uint8List.fromList(<int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // 'GIF89a'
  0x01, 0x00, 0x01, 0x00, // ширина/высота 1x1
  0x80, 0x00, 0x00, // GCT, фон, aspect
  0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, // палитра: чёрный, белый
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // дескриптор
  0x02, 0x02, 0x44, 0x01, 0x00, // LZW-данные
  0x3B, // трейлер
]);

GenerationRequest _routerAiImageRequest(
  String prompt, [
  Map<String, dynamic> params = const <String, dynamic>{},
]) =>
    GenerationRequest(
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': prompt},
      ],
      stream: false,
      parameters: Map<String, dynamic>.of(params),
    );

Future<List<T>> _drain<T>(Stream<T> s) async {
  final out = <T>[];
  await for (final e in s) {
    out.add(e);
  }
  return out;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('a2_8_fixes');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HttpOverrides.global = _StubHttpOverrides();
    // Даём глобальным store/настройкам завершить возможную отложенную
    // загрузку из SharedPreferences, прежде чем тесты запускают запросы.
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    _sent.clear();
    _handler = null;
  });

  test('A2-8-T-EMPTY: 200 с пустым data и usage.cost — ошибка называет '
      'причину и показывает оплаченную сумму, опрос не начинается',
      () async {
    _handler = (req) async {
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{
          'data': <dynamic>[],
          'usage': <String, dynamic>{'cost': 3.4},
        }),
      );
    };

    final events = await _drain(
      ImagesApiExecutor().run(_routerAiImageRequest('пустой ответ')),
    );

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    // Сумма оплаченной, но пустой генерации показана.
    expect(failures.single.error.message, contains('3.4'));
    expect(failures.single.error.message, contains('Оплачено'));
    expect(failures.single.error.message, contains('Провайдер не вернул'));
    // Опрос не начинается: только один POST, GET-запросов нет.
    expect(_sent, hasLength(1));
    expect(_sent.single.method, 'POST');
  });

  test('A2-8-T-EMPTY (reason): error.message из тела попадает в карточку '
      'вместе с оплаченной суммой', () async {
    _handler = (req) async {
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{
          'data': <dynamic>[],
          'error': <String, dynamic>{'message': 'content policy violation'},
          'usage': <String, dynamic>{'cost': 1.2},
        }),
      );
    };

    final events = await _drain(
      ImagesApiExecutor().run(_routerAiImageRequest('пустой с причиной')),
    );

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.error.message, contains('content policy'));
    expect(failures.single.error.message, contains('1.2'));
    expect(_sent.where((r) => r.method == 'GET'), isEmpty);
  });

  test('A2-8-T-TEXT: текстовый ответ диалоговой модели возвращается в чат, '
      'опрос /media/chatcmpl-… не начинается', () async {
    _handler = (req) async {
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{
          'id': 'chatcmpl-a2-8-abc123',
          'object': 'chat.completion',
          'choices': <dynamic>[
            <String, dynamic>{
              'index': 0,
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': 'Просто текстовый ответ модели',
              },
              'finish_reason': 'stop',
            },
          ],
        }),
      );
    };

    final events = await _drain(
      ImagesApiExecutor().run(_routerAiImageRequest('текст вместо картинки')),
    );

    // Текст модели в чате — не ошибка.
    expect(events.whereType<GenerationFailure>(), isEmpty,
        reason: 'текстовый ответ не ошибка: «Модель не найдена» не приходит');
    final deltas = events.whereType<GenerationDelta>().toList();
    expect(deltas, isNotEmpty);
    expect(deltas.map((d) => d.content).join(),
        contains('Просто текстовый ответ модели'));

    // Опрос chatcmpl не начинается: ни одного GET.
    expect(_sent.where((r) => r.method == 'GET'), isEmpty);
    expect(_sent, hasLength(1));
    expect(_sent.single.method, 'POST');
  });

  test('A2-8-T-REFS: повтор прерванного image-to-image переотправляет '
      'референсы — запись хранит пути, повтор кодирует их в data-URI',
      () async {
    final dir = await Directory.systemTemp.createTemp('a2_8_refs');
    final refFile = File('${dir.path}/ref.png');
    await refFile.writeAsBytes(_pngBytes);
    final syncId = 'imgsync_a2_8_t3';
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImageSync,
      jobId: syncId,
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'recraft/recraft-v4-pro',
      prompt: 'нарисуй кота по референсу',
      parameters: <String, dynamic>{
        'aspect_ratio': '1:1',
        'images_paths': <String>[refFile.path],
      },
    ));

    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'data': <dynamic>[
              <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
            ],
            'usage': <String, dynamic>{'cost': 3.4},
          }),
        );
      }
      return _StubReply(404, '{}');
    };

    // Явный «Повторить» — путь кнопки карточки «Генерация прервана».
    await retryInterruptedSyncImage(syncId);

    final posts = _sent
        .where((r) =>
            r.method == 'POST' &&
            Uri.parse(r.url).path.endsWith('/images'))
        .toList();
    expect(posts, hasLength(1), reason: 'ровно один новый запрос');
    final body = jsonDecode(posts.single.body) as Map<String, dynamic>;
    final refs = body['input_references'] as List?;
    expect(refs, isNotNull,
        reason: 'молчаливого text-to-image нет: референс переотправлен');
    expect(refs, isNotEmpty);
    final url =
        ((refs!.first as Map)['image_url'] as Map)['url'] as String;
    expect(url, startsWith('data:image/png;base64,'));

    // Запись повтора стёрта; повторный вызов не создаёт второй запрос.
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == syncId), isFalse);
    await retryInterruptedSyncImage(syncId);
    expect(
      _sent.where((r) => r.method == 'POST'),
      hasLength(1),
      reason: 'повторный тап не создаёт второй запрос',
    );
  });

  test('A2-8-T-GIF: GIF принимается референсом (первый кадр в PNG), '
      'HEIC честно отклонён отбором; полный путь исполнителя кодирует '
      'GIF-путь в input_references', () async {
    final dir = await Directory.systemTemp.createTemp('a2_8_gif');
    final gif = File('${dir.path}/ref.gif');
    await gif.writeAsBytes(_gifBytes);

    // 1) GIF -> data-URI первого кадра в PNG.
    final uri = await mediaReferenceDataUri(gif);
    expect(uri, isNotNull);
    expect(uri!, startsWith('data:image/png;base64,'));

    // 2) Отбор референсов принимает gif и отклоняет heic с сообщением.
    final sel = selectMediaReferenceFiles(
      paths: <String>[gif.path, '${dir.path}/photo.heic'],
      maxReferenceImages: 4,
    );
    expect(sel.accepted, hasLength(1));
    expect(sel.accepted.single, gif.path);
    expect(sel.rejectedWrongType, 1,
        reason: 'HEIC честно отклоняется отбором до отправки');

    // 3) Полный путь исполнителя: images_paths -> input_references.
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'data': <dynamic>[
              <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
            ],
          }),
        );
      }
      return _StubReply(404, '{}');
    };
    final events = await _drain(
      ImagesApiExecutor().run(
        _routerAiImageRequest('по гифке', <String, dynamic>{
          'images_paths': <String>[gif.path],
        }),
      ),
    );
    expect(events.whereType<GenerationFailure>(), isEmpty);
    final post = _sent
        .where((r) =>
            r.method == 'POST' &&
            Uri.parse(r.url).path.endsWith('/images'))
        .single;
    final body = jsonDecode(post.body) as Map<String, dynamic>;
    final refs = body['input_references'] as List;
    final refUrl =
        ((refs.first as Map)['image_url'] as Map)['url'] as String;
    expect(refUrl, startsWith('data:image/png;base64,'));
    // Сырые ключи повторов в тело провайдера не идут.
    expect(body.containsKey('images_paths'), isFalse);
    expect(body.containsKey('images'), isFalse);
  });

  test('A2-8-STORAGE: запись повтора хранит пути референсов, а не base64',
      () {
    final rec = AsyncJobRecord(
      kind: AsyncJobRecord.kindImageSync,
      jobId: 'a2_8_store',
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'k',
      model: 'm',
      prompt: 'p',
      parameters: <String, dynamic>{
        'images': <String>['data:image/png;base64,${'A' * 1000}'],
        'images_paths': <String>['/tmp/ref.png'],
      },
    );
    expect(rec.parameters.containsKey('images'), isFalse,
        reason: 'base64 в хранилище не попадает');
    expect(rec.parameters['images_paths'], <String>['/tmp/ref.png']);

    // Round-trip через JSON сохраняет гарантию.
    final back = AsyncJobRecord.fromJson(
      Map<String, dynamic>.of(jsonDecode(jsonEncode(rec.toJson()))
          as Map<String, dynamic>),
    );
    expect(back.parameters.containsKey('images'), isFalse);
    expect(back.parameters['images_paths'], <String>['/tmp/ref.png']);
  });
}
