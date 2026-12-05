// Copyright (c) 2026 Minkail. All rights reserved.

// R-AUTH-1-switch: живые тесты переключения активного подключения
// Polza <-> RouterAI (T-SWITCH) и выхода по ротации ключа (T-ROTATE).
//
// Полный трассируемый путь:
//   UI («Использовать в чате» / выбор модели в панели подключения)
//     -> RouterAiAuthService.applyToSettings() (settings.baseUrl = routerai)
//     -> effectiveConfig() (выбор провайдера при двух сессиях)
//     -> ActiveModelController._catalogConnectionId() (каталог 'routerai')
//     -> ChatService._round (401 -> routerAiAuth.logout())
//     -> состояние сессии (unauthenticated, ключ очищен).
//
// R-AUTH-1-switch-heal1 (лог CI run 47546420095, шаг 9 Analyze Code):
// фейковый HTTP-слой приведён к интерфейсу SDK (Flutter 3.35.7) —
// 4 ошибки и 1 warning анализатора, все в этом файле:
//  1) :65 invalid_override — HttpClient.maxConnectionsPerHost в SDK
//     объявлен как int?: поле фейка стало `int?` (неявный сеттер —
//     void Function(int?), как требует интерфейс);
//  2) :222 non_abstract_class_inherits_abstract_member — у фейка
//     ответа не было метода `redirect` интерфейса HttpClientResponse;
//     неперечисленные члены покрыты `noSuchMethod` — тем же паттерном,
//     что у соседних фейков HttpClient/HttpClientRequest/HttpHeaders
//     этого файла;
//  3) :249 override_on_non_overriding_member — интерфейс
//     HttpClientResponse этого SDK не объявляет `shouldFollowRedirect`:
//     геттер (вместе с @override) удалён;
//  4) :252 non_type_as_type_argument (x2) — тип `RedirectRecord` не
//     экспортируется dart:io: геттер `redirects` удалён, член
//     покрывается noSuchMethod (см. п.2).
// Логика самих тестов не менялась.
//
// R-AUTH-1-switch-heal2 (лог CI run 47546796263): у фейка ответа
// возвращён ТИПИРОВАННЫЙ геттер `redirects` (`List<RedirectInfo>` —
// RedirectInfo экспортируется dart:io): package:http (IOClient.send)
// читает `response.redirects` безусловно, и чтение через noSuchMethod
// роняло каждый HTTP-обмен фейка TypeError «type 'Null' is not a
// subtype of List<RedirectInfo>». Этот фикс корректен и сохранён.
//
// R-AUTH-1-fix-runtests (лог CI run 47547435485, HEAD 7b82117, шаг
// Run tests: оба теста падали «Expected: true / Actual: <false>» на
// ПЕРВОМ isAuthenticated сразу после polzaAuth.load()/routerAiAuth
// .load() — точка :391 T-SWITCH и :451 T-ROTATE). Настоящая причина
// (проверена по фактическому коду lib/core/storage.dart и
// lib/core/auth/polza_auth_service.dart @ 7b82117), НЕ префиксы:
//  1) harness НЕ вызывал storage.init(): Storage держит
//     `SharedPreferences? _prefs`, присваиваемый ТОЛЬКО в init().
//     Без init() _prefs == null — storage.setString молча возвращал
//     false (ничего не записывал), storage.getString возвращал null.
//     Токены не попадали в хранилище, оба OAuth-сервиса не
//     восстанавливали сессию -> isAuthenticated == false в ОБОИХ
//     тестах детерминированно. В проде init() вызывает стартер
//     приложения — бага продакшена нет, правка только в harness;
//  2) каноническая форма токена Polza — 'pza_...' (ПОДЧЁРКИВАНИЕ):
//     SecureTokenStore.readAccessToken стирает токены без
//     startsWith('pza_'). Heal2 записывал 'pza-...' (дефис) — такой
//     токен стирался ещё на чтении. RouterAI-токен обязан иметь форму
//     'sk-...' (дефис) — это уже было верно. Токены приведены к
//     каноническим формам обоих хранилищ.
//
// R-AUTH-1-fix2-analyze (лог CI run 47549462925, шаг 9 Analyze Code,
// HEAD f4f1ef3): единственная error-пара анализатора —
//  1) :222:33 invalid_override — «'_FakeHttpClientRequest.done'
//     ('Future<HttpClientRequest> Function()') isn't a valid override
//     of 'HttpClientRequest.done' ('Future<HttpClientResponse>
//     Function()')»;
//  2) :222:41 return_of_invalid_type — «A value of type
//     'Future<HttpClientResponse>' can't be returned from the function
//     'done' because it has a return type of 'Future<HttpClientRequest>'».
// В dart:io HttpClientRequest.done объявлен как
// `Future<HttpClientResponse> get done` — тип геттера фейка приведён
// к интерфейсу (close() фейка уже возвращает Future<HttpClientResponse>).
// Логика тестов не менялась.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/auth/polza_auth_service.dart';
import 'package:gentech_chat/core/auth/routerai_auth_service.dart';
import 'package:gentech_chat/core/generation/active_model_controller.dart';
import 'package:gentech_chat/core/storage.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Все сетевые запросы тестов замыкаются локально:
///  - POST .../chat/completions — 401 «Invalid API key» (ротация ключа);
///  - всё остальное (GET /models каталогов Polza/RouterAI/global) —
///    200 с пустым списком, чтобы фоновые синхронизации каталога
///    не уходили в сеть и не роняли тест недетерминированной ошибкой.
Future<HttpClientResponse> _route(
  String method,
  Uri uri,
  List<int> body,
) async {
  final path = uri.toString();
  if (method == 'POST' && path.contains('/chat/completions')) {
    return _FakeHttpClientResponse(
      401,
      jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{'message': 'Invalid API key: key rotated'},
      }),
    );
  }
  return _FakeHttpClientResponse(200, jsonEncode(<String, dynamic>{'data': []}));
}

class _FakeHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient();
}

class _FakeHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 30);

  // R-AUTH-1-switch-heal1: в SDK это `int?` — неявный сеттер обязан
  // принимать int? (invalid_override на `int`).
  @override
  int? maxConnectionsPerHost = 0;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    return _FakeHttpClientRequest(method, url, _route);
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) =>
      openUrl(method, Uri.parse('https://$host:$port$path'));

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) {}

  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) {}

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.method, this._uri, this.handler);

  final String method;
  final Uri _uri;
  final Future<HttpClientResponse> Function(String method, Uri uri, List<int> body)
      handler;
  final List<int> _buffer = <int>[];

  @override
  Uri get uri => _uri;

  @override
  HttpHeaders get headers => _FakeHttpHeaders();

  @override
  void add(List<int> data) => _buffer.addAll(data);

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      _buffer.addAll(chunk);
    }
  }

  @override
  Future<HttpClientResponse> close() => handler(method, _uri, _buffer);

  // R-AUTH-1-fix2-analyze: интерфейс dart:io объявляет
  // `Future<HttpClientResponse> get done` — прежний тип фейка
  // (Future<HttpClientRequest>) был invalid_override.
  @override
  Future<HttpClientResponse> get done => close();

  @override
  Future<void> flush() async {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  int get contentLength => _buffer.length;

  @override
  set contentLength(int? value) {}

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, String> _values = <String, String>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) =>
      _values[name.toLowerCase()] = value.toString();

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) =>
      _values[name.toLowerCase()] = value.toString();

  @override
  String? value(String name) => _values[name.toLowerCase()];

  @override
  void forEach(void Function(String name, List<String> values) action) =>
      _values.forEach((k, v) => action(k, <String>[v]));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse(this._statusCode, this._body);

  final int _statusCode;
  final String _body;
  final HttpHeaders _headers = _FakeHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  int get statusCode => _statusCode;

  @override
  String get reasonPhrase => '';

  @override
  int get contentLength => utf8.encode(_body).length;

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  X509Certificate? get certificate => null;

  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  Future<Socket> detachSocket() => throw UnsupportedError('detachSocket');

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[
      utf8.encode(_body),
    ]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  // R-AUTH-1-switch-heal1: метод `redirect` интерфейса HttpClientResponse
  // (и прочие неперечисленные члены) покрывается noSuchMethod — тот же
  // паттерн, что у соседних фейков этого файла. Геттер
  // shouldFollowRedirect удалён: интерфейс HttpClientResponse этого SDK
  // его не объявляет.
  //
  // R-AUTH-1-switch-heal2: геттер `redirects` ТИПИРОВАННЫЙ —
  // `List<RedirectInfo>` (RedirectInfo экспортируется dart:io).
  // package:http (IOClient.send) безусловно читает `response.redirects`:
  // чтение через noSuchMethod возвращало null — TypeError ронял каждый
  // HTTP-обмен фейка. Паттерн test/a6_oauth_live_refresh_test.dart.
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Инициализация изолированного состояния теста: чистый SharedPreferences,
/// чистые глобальные stores и восстановленные OAuth-сессии обоих
/// провайдеров из раздельных ключей хранилища.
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
  // R-AUTH-1-fix-runtests: обязательно связываем глобальный Storage с
  // SharedPreferences — _prefs присваивается ТОЛЬКО в init(). Без этого
  // storage.setString молча ничего не пишет (возвращает false), а
  // storage.getString всегда возвращает null: токены не попадают в
  // хранилище и OAuth-сессии не восстанавливаются ни в одном тесте.
  await storage.init();
  await settings.load();
  await presets.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = _FakeHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  test('R-AUTH-1-T-SWITCH: обе сессии активны -> выбор RouterAI '
      'переключает effectiveConfig, модель сохраняется, каталог routerai',
      () async {
    await _resetState();

    // Given: пользователь авторизован одновременно и в Polza AI, и в
    // RouterAI; раздельное хранение ключей (pza_... / sk-...). Форма
    // токена валидируется хранилищем при чтении: Polza обязывает
    // канонический префикс 'pza_' (ПОДЧЁРКИВАНИЕ, SecureTokenStore),
    // RouterAI — 'sk-' (RouterAiTokenStore). Токены без канонического
    // префикса хранилище стирает ещё на этапе чтения.
    await storage.setString(
        'polza_secure_access_token_v1', 'pza_r_auth_1_switch_token_0001');
    await storage.setString(
        'routerai_secure_access_token_v1', 'sk-r_auth_1_switch_token_0001');
    await polzaAuth.load();
    await routerAiAuth.load();

    expect(polzaAuth.isAuthenticated, isTrue,
        reason: 'сессия Polza восстановлена из хранилища');
    expect(routerAiAuth.isAuthenticated, isTrue,
        reason: 'сессия RouterAI восстановлена из хранилища');

    // Активна Polza: настройки указывают на Polza, сессия применена
    // (как после «Использовать в чате» в карточке Polza).
    polzaAuth.applyToSettings();
    expect(effectiveConfig().baseUrl, PolzaAuthService.polzaBaseUrl);
    expect(
      effectiveConfig().baseUrl.toLowerCase().contains('routerai.ru'),
      isFalse,
    );

    // Системный дефолтный пресет создаётся в Polza-фазе: его адрес и ключ
    // снапшотят Polza-подключение — ровно сценарий застоявшегося пресета,
    // из-за которого контроллер раньше резолвил не тот каталог.
    await presets.updateActivePresetModel('openai/gpt-4o-mini');
    expect(effectiveConfig().model, 'openai/gpt-4o-mini');

    // When: пользователь нажал «Использовать в чате» в карточке RouterAI
    // (тот же путь, что и выбор модели в панели подключения: сначала
    // активация подключения, затем сохранение модели).
    routerAiAuth.applyToSettings();

    // Then: effectiveConfig() переключился на RouterAI.
    expect(effectiveConfig().baseUrl, RouterAiAuthService.routeraiBaseUrl);
    expect(effectiveConfig().apiKey, routerAiAuth.accessToken,
        reason: 'запросы уходят с живым sk-... токеном RouterAI');
    expect(settings.baseUrl, RouterAiAuthService.routeraiBaseUrl);
    expect(settings.apiKey, routerAiAuth.accessToken);

    // Модель сохраняется в активный пресет без ошибки.
    await presets.updateActivePresetModel('deepseek/deepseek-chat');
    expect(presets.active?.model, 'deepseek/deepseek-chat');
    expect(effectiveConfig().model, 'deepseek/deepseek-chat');

    // ActiveModelController резолвит модель из каталога 'routerai':
    // резолв подключения согласован с effectiveConfig().
    final controller =
        ActiveModelController(presetController: presets);
    addTearDown(controller.dispose);
    expect(controller.catalogConnectionIdForTest(), 'routerai',
        reason: 'при активном RouterAI контроллер берёт каталог routerai');
    await controller.syncModel('deepseek/deepseek-chat');
    expect(controller.catalogConnectionIdForTest(), 'routerai');
  });

  test('R-AUTH-1-T-ROTATE: HTTP 401 от RouterAI -> logout, ключ очищен, '
      'ошибка 401 доходит до чата', () async {
    await _resetState();

    // Given: ключ RouterAI перевыпущен в личном кабинете — старый sk-...
    // мгновенно мёртв (проверка через публичный /models невозможна: он
    // всегда отвечает 200, поэтому живость подтверждается реактивно по 401).
    // Форма 'sk-...' обязательна: хранилище стирает токены без
    // канонического префикса ещё на этапе чтения.
    await storage.setString(
        'routerai_secure_access_token_v1', 'sk-rotated_dead_token_0001');
    await routerAiAuth.load();
    expect(routerAiAuth.isAuthenticated, isTrue);
    // Сессия применена к настройкам: адрес — routerai.
    expect(settings.baseUrl, RouterAiAuthService.routeraiBaseUrl);

    // When: пользователь отправляет сообщение через RouterAI, сервер
    // отвечает HTTP 401.
    final service = ChatService();
    Object? caught;
    try {
      await for (final _ in service.sendMessage(
        baseUrl: RouterAiAuthService.routeraiBaseUrl,
        apiKey: routerAiAuth.accessToken,
        model: 'deepseek/deepseek-chat',
        messages: const <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'привет'},
        ],
      )) {
        // чunks не важны — раунд падает сразу.
      }
    } on ChatServiceException catch (e) {
      caught = e;
    }

    // Then: ошибка доходит до чата как исключение 401 (карточка AuthError).
    final ex = caught;
    expect(ex, isA<ChatServiceException>(),
        reason: '401 не глотается — карточка AuthError показывается');
    expect((ex as ChatServiceException).statusCode, 401);

    // Сессия RouterAI закрыта: старый токен очищен везде.
    expect(routerAiAuth.isAuthenticated, isFalse,
        reason: 'протухший токен не остаётся в состоянии authenticated');
    expect(routerAiAuth.status, RouterAiAuthStatus.unauthenticated);
    expect(routerAiAuth.accessToken, isEmpty);
    final stored = await storage.getString('routerai_secure_access_token_v1');
    expect(stored ?? '', isEmpty,
        reason: 'старый sk-... удалён из хранилища');
    expect(settings.apiKey.trim(), isEmpty,
        reason: 'мертвый ключ убран и из настроек');
    // Карточка RouterAI в настройках переходит в «Войти через RouterAI»
    // (RouterAiAuthSection слушает routerAiAuth и рендерит unsigned-состояние
    // при isAuthenticated == false).
  });
}
