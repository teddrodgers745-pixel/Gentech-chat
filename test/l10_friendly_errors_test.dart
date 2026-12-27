// Copyright (c) 2026 Minkail. All rights reserved.

// L10-friendly-errors: живые тесты человеческих ошибок.
//  * L10-ERR-T-DNS — PKCE получил DNS-исключение с hostname/errno/токеном:
//    UI показывает короткое сообщение и «Повторить», без DioException/
//    SocketException/errno/hostname/токена.
//  * L10-ERR-T-RETRY — «Повторить» запускает НОВЫЙ PKCE-flow; старый
//    одноразовый код не используется, обмен идёт ровно одним POST на
//    документированный token endpoint с корректными JSON-заголовками/телом.
//  * L10-ERR-T-402 — 402 «недостаточно средств» сохраняет смысл причины,
//    не переименовывается в сетевой сбой и не предлагает бесплатный повтор.
//  * L10-ERR-T-SECRET — ошибка поиска/аудио с `$e` и секретом: в UI/истории
//    нет секрета и сырого стека, классификация сохранена.
//  * L10-ERR-T-GREEN — набор тестов зелёный (проверка безопасного маппера).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/auth/polza_auth_service.dart';
import 'package:gentech_chat/core/auth/routerai_auth_service.dart';
import 'package:gentech_chat/core/errors/friendly_error.dart';
import 'package:gentech_chat/core/generation/audio_executors.dart';
import 'package:gentech_chat/core/generation/generation_event.dart';
import 'package:gentech_chat/core/generation/generation_request.dart';
import 'package:gentech_chat/core/models/gen_error.dart';
import 'package:gentech_chat/core/models/gen_error_mapper.dart';
import 'package:gentech_chat/core/storage.dart';
import 'package:gentech_chat/features/chat/widgets/error_bubble.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/widgets/routerai_auth_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------- перехват HTTP для Dio/package:http ----------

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
  final Object body;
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
  Future<HttpClientRequest> getUrl(Uri url) async => _StubRequest('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) async =>
      _StubRequest('POST', url);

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
    if (h == null) {
      // L10-friendly-errors-heal1: _StubResponse не const (у него
      // инициализатор поля _headers), тело — List<int> (utf8.encode).
      _done.complete(_StubResponse(500, utf8.encode('no handler')));
      return _done.future;
    }
    final reply = await h(rec);
    final bytes = reply.body is String
        ? utf8.encode(reply.body as String)
        : List<int>.of(reply.body as List<int>);
    _done.complete(_StubResponse(reply.statusCode, bytes));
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
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final List<int> _body;

  _StubResponse(this.statusCode, this._body);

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
  bool get persistentConnection => false;
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[_body]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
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

Future<void> _resetState() async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'apiKey': '',
    'baseUrl': '',
    'model': '',
    'systemPrompt': '',
    'searchMode': 'off',
    'webSearchMode': 'off',
    'providerSort': 'price',
    'reasoningLevel': '',
    'reasoningByModel': '',
    'presets': '[]',
    'activePresetId': '',
  });
  await storage.init();
  await settings.load();
  await presets.load();
  polzaAuth.debugResetSession();
  routerAiAuth.debugResetSession();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = _StubHttpOverrides();
    const MethodChannel urlChannel =
        MethodChannel('plugins.flutter.io/url_launcher');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlChannel, (call) async {
      return true;
    });
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() async {
    _sent.clear();
    _handler = null;
    await _resetState();
  });

  testWidgets('L10-ERR-T-DNS: PKCE DNS-исключение с hostname/errno/токеном — '
      'в карточке короткое сообщение и «Повторить» без технического дампа',
      (tester) async {
    const secret = 'pza_super_secret_token_1234567890';

    // L10-friendly-errors-heal2: сетевая часть PKCE и чтение хранилища —
    // реальные асинхронные операции (Dio/HttpClient + SharedPreferences).
    // В fake-async зоне testWidgets их ожидание до pumpWidget не получает
    // продвижения таймеров/событий и тест висел до 10-минутного тайм-аута
    // (CI run 49355148855). Выполняем их в tester.runAsync (тот же приём,
    // что в i1_image_job_persistence_test / g1 / r_media-тестах), затем
    // обычный pumpWidget для проверки UI.
    String msg = '';
    String diag = '';
    bool canRetry = false;
    String debugRaw = '';
    String debugErr = '';

    await tester.runAsync(() async {
      _handler = (req) async {
        if (req.method == 'POST' &&
            req.url == RouterAiAuthService.routeraiTokenEndpoint) {
          throw const SocketException(
            "Failed host lookup: 'routerai.ru' (OS Error: Name or service "
            "not known, errno = 7) token=$secret",
          );
        }
        return const _StubReply(200, '{}');
      };

      final pkce = PkcePair.generate();
      routerAiAuth.debugSeedPendingPkceForTest(
        pkce,
        'http://127.0.0.1:8080/auth/routerai/callback',
      );
      final ok = await routerAiAuth.handleCallbackUri(Uri.parse(
        'http://127.0.0.1:8080/auth/routerai/callback'
        '?code=one_time_old_code&state=${pkce.state}',
      ));
      expect(ok, isFalse);

      msg = routerAiAuth.errorMessage ?? '';
      diag = routerAiAuth.errorDiagnostic ?? '';
      canRetry = routerAiAuth.canRetryError;

      debugRaw =
          await storage.getString(RouterAiAuthService.debugRawKey) ?? '';
      debugErr =
          await storage.getString(RouterAiAuthService.debugErrorKey) ?? '';
    });

    expect(msg, contains('Не удалось подключиться'));
    expect(msg, contains('Проверьте интернет'));
    expect(msg, isNot(contains('DioException')));
    expect(msg, isNot(contains('SocketException')));
    expect(msg, isNot(contains('errno')));
    expect(msg, isNot(contains('routerai.ru')));
    expect(msg, isNot(contains(secret)));
    expect(canRetry, isTrue);

    // Диагностика редактируется: токен вычищен, технические детали — нет.
    expect(diag, isNot(contains(secret)));
    expect(diag, contains('routerai.ru'));
    expect(diag, contains('errno'));

    // Токен не сохраняется в отладочные ключи хранилища.
    expect(debugRaw, isNot(contains(secret)));
    expect(debugErr, isNot(contains(secret)));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: RouterAiAuthSection()),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Повторить'), findsOneWidget,
        reason: 'для сетевой ошибки нужна кнопка повтора действия');
    expect(
      find.byKey(const ValueKey<String>('routerai_auth_retry_button')),
      findsOneWidget,
    );
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .join('\n');
    expect(texts, isNot(contains('DioException')));
    expect(texts, isNot(contains('SocketException')));
    expect(texts, isNot(contains('errno')));
    expect(texts, isNot(contains('routerai.ru')));
    expect(texts, isNot(contains(secret)));
  });

  test('L10-ERR-T-RETRY: повтор запускает новый PKCE-flow — старый код '
      'не используется, ровно один POST с корректным телом/заголовками',
      () async {
    const oldCode = 'one_time_old_code';
    const newCode = 'fresh_code_for_new_flow';
    var failFirst = true;

    _handler = (req) async {
      final isToken =
          req.method == 'POST' &&
          req.url == RouterAiAuthService.routeraiTokenEndpoint;
      if (!isToken) {
        // L10-friendly-errors-heal1: jsonEncode — не const-выражение,
        // const у _StubReply снят.
        return _StubReply(200, jsonEncode(<String, dynamic>{'data': []}));
      }
      if (failFirst) {
        failFirst = false;
        throw const SocketException(
          "Failed host lookup: 'routerai.ru' (OS Error: ..., errno = 7)",
        );
      }
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{'key': 'sk-new-flow-token'}),
      );
    };

    // Первый (аварийный) flow: DNS-сбой при обмене одноразового кода.
    final oldPkce = PkcePair.generate();
    routerAiAuth.debugSeedPendingPkceForTest(
      oldPkce,
      'http://127.0.0.1:18080/auth/routerai/callback',
    );
    await routerAiAuth.handleCallbackUri(Uri.parse(
      'http://127.0.0.1:18080/auth/routerai/callback'
      '?code=$oldCode&state=${oldPkce.state}',
    ));
    expect(routerAiAuth.errorMessage, contains('Не удалось подключиться'));
    expect(routerAiAuth.debugPendingPkceForTest, isNull,
        reason: 'старый одноразовый PKCE сбрасывается, не переиспользуется');
    final tokenPostsBefore =
        _sent.where((r) => r.url == RouterAiAuthService.routeraiTokenEndpoint);
    expect(tokenPostsBefore, hasLength(1));
    expect(tokenPostsBefore.single.body, contains(oldCode));

    // Пользователь нажал «Повторить» (то же действие, что у кнопки).
    await routerAiAuth.retryAuthFlow();
    final newPkce = routerAiAuth.debugPendingPkceForTest;
    expect(newPkce, isNotNull);
    expect(newPkce!.codeVerifier, isNot(oldPkce.codeVerifier),
        reason: 'повтор — новый PKCE-flow, а не старый verifier');
    expect(newPkce.state, isNot(oldPkce.state));

    // Новый callback приходит с новым кодом; обмен — один POST.
    // L49-A: callback обязан точно совпасть с redirect_uri активной
    // сессии (порт loopback-сервера нового flow, не старого).
    final redirectUri = routerAiAuth.debugPendingRedirectUriForTest;
    expect(redirectUri, isNotNull);
    final ok = await routerAiAuth.handleCallbackUri(Uri.parse(
      '$redirectUri?code=$newCode&state=${newPkce.state}',
    ));
    expect(ok, isTrue);
    expect(routerAiAuth.isAuthenticated, isTrue);

    final tokenPostsAfter =
        _sent.where((r) => r.url == RouterAiAuthService.routeraiTokenEndpoint)
            .toList();
    expect(tokenPostsAfter, hasLength(2),
        reason: 'ровно одна НОВАЯ попытка обмена после повтора');
    final last = tokenPostsAfter.last;
    final decoded = jsonDecode(last.body) as Map<String, dynamic>;
    expect(decoded['code'], newCode);
    expect(decoded['code'], isNot(oldCode));
    expect(decoded['code_verifier'], newPkce.codeVerifier);
    expect(decoded['callback_url'], contains('/auth/routerai/callback'));
    expect(decoded.containsKey('grant_type'), isFalse,
        reason: 'RouterAI token endpoint не принимает grant_type');
    expect(last.headers['content-type'] ?? '',
        contains('application/json'));
    expect(last.headers['accept'] ?? '', contains('application/json'));

    await routerAiAuth.logout();
  });

  testWidgets('L10-ERR-T-402: 402 «недостаточно средств» сохраняет смысл, '
      'не становится сетевым сбоем и не предлагает бесплатный повтор',
      (tester) async {
    final f = FriendlyError.fromStatus(
      402,
      jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{
          'message': 'Insufficient funds: balance is too low',
        },
      }),
    );
    expect(f.kind, FriendlyErrorKind.payment);
    expect(f.userMessage, contains('Insufficient funds'));
    expect(f.userMessage.toLowerCase(), contains('оплат'));
    expect(f.userMessage.toLowerCase(), isNot(contains('сетев')));
    expect(f.userMessage.toLowerCase(), isNot(contains('подключ')));
    expect(f.userMessage.toLowerCase(), isNot(contains('повтор')));
    expect(f.retryable, isFalse);

    final gen = GenErrorMapper.fromStatusCode(
      402,
      jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{'message': 'Insufficient funds'},
      }),
    );
    expect(gen, isA<InsufficientFunds>());
    expect(gen.message, contains('Insufficient funds'));
    expect(gen.message, isA<String>());

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ErrorBubble(
            error: InsufficientFunds(details: 'Insufficient funds'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Ошибка оплаты или лимита'), findsOneWidget);
    expect(find.textContaining('Insufficient funds'), findsOneWidget);
    expect(find.text('Повторить'), findsNothing,
        reason: '402 не должен предлагать бесплатный повтор как сетевой сбой');
    expect(find.text('Настройки'), findsOneWidget);
  });

  test('L10-ERR-T-SECRET: ошибка аудио/поиска с \$e и секретом — '
      'в UI/истории нет секрета и сырого стека, классификация сохранена',
      () async {
    const secret = 'pza_audio_secret_token_000111';
    _handler = (req) async {
      throw const SocketException(
        "Failed host lookup: 'routerai.ru' (OS Error: ..., errno = 7) "
        "token=$secret",
      );
    };

    final events = await _drain(
      AudioTranscriptionExecutor().run(
        const GenerationRequest(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'sk-test-audio-key',
          model: 'openai/whisper-1',
          messages: <Map<String, dynamic>>[
            <String, dynamic>{
              'role': 'user',
              'content': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'input_audio',
                  'input_audio': <String, dynamic>{
                    'data': 'AAAA',
                    'format': 'wav',
                  },
                },
              ],
            },
          ],
          stream: false,
        ),
      ),
    );
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    final err = failures.single.error;
    expect(err, isA<NetworkError>(),
        reason: 'полезная классификация сетевого сбоя сохранена');
    expect(err.code, 'network');
    expect(err.message, isNot(contains(secret)));
    expect(err.message, isNot(contains('SocketException')));
    expect(err.message, isNot(contains('errno')));
    expect(err.message, isNot(contains(secret)));
    expect(err.message, isNot(contains('#0')));

    // Та же защита для безопасного текста ошибки поиска.
    final searchMsg = ChatService.searchErrorTextForTest(
      const SocketException(
        "Failed host lookup: 'routerai.ru' token=$secret",
      ),
    );
    expect(searchMsg, contains('Не удалось подключиться'));
    expect(searchMsg, isNot(contains(secret)));
    expect(searchMsg, isNot(contains('SocketException')));
    expect(searchMsg, isNot(contains('errno')));

    // Старые записи истории отображаются безопасным mapper'ом без
    // разрушения исходных данных.
    final old = GenErrorMapper.fromCode(
      'unknown',
      details: 'DioException [connection error]: Failed host lookup '
          'token=$secret',
    );
    expect(old.message, isNot(contains(secret)));
    expect(old.message, isNot(contains('DioException')));
    expect(old.message, isNot(contains('Failed host lookup')));
  });

  test('L10-ERR-T-GREEN: безопасный mapper и классификатор согласованы',
      () {
    final f = FriendlyError.fromStatus(
      429,
      jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{'message': 'Too many requests'},
      }),
    );
    expect(f.kind, FriendlyErrorKind.rateLimit);
    expect(f.userMessage, contains('429'));
    expect(GenErrorMapper.fromCode('network', details: 'DioException x')
        .message, isNot(contains('DioException')));
  });
}
