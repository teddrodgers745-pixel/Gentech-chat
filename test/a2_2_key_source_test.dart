// A2-2: ключ и адрес всегда из одного источника.
//
// A2-2-T-KEY: залогинена Polza; RouterAI-пресет с пустым apiKey и пустой
//   settings.apiKey -> исходящий запрос НЕ несёт токен Polza: при
//   разрешении подключения бросается честная ошибка «нет ключа RouterAI».
// A2-2-T-LOGOUT: 401 на запросе с чужим ключом НЕ разлогинивает сессию
//   RouterAI; 401 на ключе RouterAI-сессии закрывает ТОЛЬКО её.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/auth/polza_auth_service.dart';
import '../lib/core/auth/routerai_auth_service.dart';
import '../lib/models/preset.dart';
import '../lib/services/chat_service.dart';

void _resetGlobals() {
  settings
    ..apiKey = ''
    ..baseUrl = ''
    ..model = ''
    ..systemPrompt = ''
    ..searchMode = 'off'
    ..webSearchMode = 'off'
    ..searchToolModel = ''
    ..customSearchApiKey = ''
    ..webSearchSupported = false
    ..providerSearchSupported = false;
}

Future<void> _clearPresets() async {
  await presets.clearActive();
  for (final p in presets.items.toList()) {
    if (p.id != PresetStore.defaultPresetId) {
      await presets.remove(p.id);
    }
  }
  final def = presets.byId(PresetStore.defaultPresetId);
  if (def != null) {
    def
      ..baseUrl = ''
      ..apiKey = ''
      ..model = '';
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, String>{});
    _resetGlobals();
    polzaAuth.debugResetSession();
    routerAiAuth.debugResetSession();
    await _clearPresets();
  });

  group('A2-2: effectiveConfig — ключ и адрес из одного источника', () {
    test('A2-2-T-KEY: Polza-токен не подставляется в RouterAI-подключение '
        '— честная ошибка «нет ключа RouterAI»', () async {
      polzaAuth.debugAuthenticatedSession('pza_polza_live_token_1234567890');

      final preset = Preset(
        id: 'a22-routerai-empty-key',
        name: 'RouterAI пресет',
        baseUrl: RouterAiAuthService.routeraiBaseUrl,
        apiKey: '',
        model: 'deepseek/deepseek-chat',
        systemPrompt: '',
        stream: true,
      );
      await presets.upsert(preset);
      await presets.setActive(preset.id);

      Object? caught;
      try {
        effectiveConfig();
      } on MissingConnectionKeyException catch (e) {
        caught = e;
      }

      expect(
        caught,
        isNotNull,
        reason:
            'эффективный конфиг не должен молча подменять RouterAI-подключение '
            'Polza-токеном',
      );
      final missing = caught! as MissingConnectionKeyException;
      // Карточка ошибки называет нужное подключение.
      expect(missing.providerLabel, 'RouterAI');
      expect(missing.toString(), contains('RouterAI'));
    });

    test('A2-2-T-KEY: Polza-ключ в настройках не уходит в RouterAI-пресет',
        () async {
      polzaAuth.debugAuthenticatedSession('pza_polza_live_token_1234567890');
      settings.apiKey = 'pza_manual_polza_key_0001';
      settings.baseUrl = PolzaAuthService.polzaBaseUrl;

      final preset = Preset(
        id: 'a22-routerai-empty-key-2',
        name: 'RouterAI пресет 2',
        baseUrl: RouterAiAuthService.routeraiBaseUrl,
        apiKey: '',
        model: 'deepseek/deepseek-chat',
        systemPrompt: '',
        stream: true,
      );
      await presets.upsert(preset);
      await presets.setActive(preset.id);

      Object? caught;
      try {
        effectiveConfig();
      } on MissingConnectionKeyException catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect((caught! as MissingConnectionKeyException).providerLabel,
          'RouterAI');
    });

    test('A2-2-T-KEY: RouterAI в настройках без ключа — честная ошибка',
        () async {
      settings.baseUrl = RouterAiAuthService.routeraiBaseUrl;
      settings.apiKey = '';

      Object? caught;
      try {
        effectiveConfig();
      } on MissingConnectionKeyException catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect((caught! as MissingConnectionKeyException).providerLabel,
          'RouterAI');
    });

    test('A2-2: заполненный RouterAI-пресет работает ЦЕЛИКОМ — '
        'адрес и ключ из одного источника', () async {
      polzaAuth.debugAuthenticatedSession('pza_polza_live_token_1234567890');
      final preset = Preset(
        id: 'a22-routerai-filled',
        name: 'RouterAI пресет',
        baseUrl: RouterAiAuthService.routeraiBaseUrl,
        apiKey: 'sk-preset-routerai-key-0001',
        model: 'deepseek/deepseek-chat',
        systemPrompt: '',
        stream: true,
      );
      await presets.upsert(preset);
      await presets.setActive(preset.id);

      final cfg = effectiveConfig();
      expect(cfg.baseUrl, contains('routerai.ru'));
      expect(cfg.apiKey, 'sk-preset-routerai-key-0001');
      expect(cfg.providerLabel, 'RouterAI');
    });

    test('A2-2: RouterAI в настройках с ключом — адрес и ключ из одного '
        'источника (настройки)', () async {
      settings.baseUrl = RouterAiAuthService.routeraiBaseUrl;
      settings.apiKey = 'sk-settings-key-0001';

      final cfg = effectiveConfig();
      expect(cfg.baseUrl, RouterAiAuthService.routeraiBaseUrl);
      expect(cfg.apiKey, 'sk-settings-key-0001');
      expect(cfg.providerLabel, 'RouterAI');
    });

    test('A2-2: Polza в настройках без ключа — честная ошибка «Polza AI»',
        () async {
      settings.baseUrl = PolzaAuthService.polzaBaseUrl;
      settings.apiKey = '';

      Object? caught;
      try {
        effectiveConfig();
      } on MissingConnectionKeyException catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect((caught! as MissingConnectionKeyException).providerLabel,
          'Polza AI');
    });
  });

  group('A2-2: 401-logout — только сессия, чей ключ реально ушёл в запрос',
      () {
    late _A22HttpClient httpClient;

    setUp(() {
      httpClient = _A22HttpClient();
      HttpOverrides.global = _A22HttpOverrides(httpClient);
    });

    tearDown(() {
      HttpOverrides.global = null;
    });

    test('A2-2-T-KEY: пустой ключ — честная ошибка без сетевого запроса',
        () async {
      await expectLater(
        ChatService()
            .sendMessage(
              baseUrl: 'http://a22-fake-provider.test/api/v1',
              apiKey: '   ',
              model: 'test-model',
              messages: const [
                {'role': 'user', 'content': 'привет'},
              ],
              stream: false,
            )
            .toList(),
        throwsA(isA<ChatServiceException>()),
      );
      expect(
        httpClient.requests,
        isEmpty,
        reason: 'запрос без ключа не должен покидать приложение',
      );
    });

    test('A2-2-T-LOGOUT: 401 на чужом ключе НЕ разлогинивает RouterAI-сессию',
        () async {
      routerAiAuth
          .debugAuthenticatedSession('sk-routerai-session-key-0001');
      polzaAuth.debugAuthenticatedSession('pza-polza-session-key-0001');

      await expectLater(
        ChatService()
            .sendMessage(
              baseUrl: RouterAiAuthService.routeraiBaseUrl,
              apiKey: 'sk-foreign-key-not-session-9876',
              model: 'deepseek/deepseek-chat',
              messages: const [
                {'role': 'user', 'content': 'привет'},
              ],
              stream: false,
            )
            .toList(),
        throwsA(isA<ChatServiceException>()),
      );

      expect(
        routerAiAuth.isAuthenticated,
        isTrue,
        reason: 'чужой ключ не должен закрывать сессию RouterAI',
      );
      expect(
        polzaAuth.isAuthenticated,
        isTrue,
        reason: 'чужой ключ не должен закрывать сессию Polza',
      );

      // Исходящий запрос нёс ровно чужой ключ: Polza-токен на RouterAI
      // не уходит никогда.
      expect(httpClient.requests, isNotEmpty);
      final auth = httpClient.requests.first.headers.value('authorization');
      expect(auth, 'Bearer sk-foreign-key-not-session-9876');
      expect(
        auth,
        isNot(contains('pza-')),
        reason: 'токен Polza не должен уходить на RouterAI',
      );
    });

    test('A2-2-T-LOGOUT: 401 на ключе RouterAI-сессии закрывает ТОЛЬКО её',
        () async {
      routerAiAuth
          .debugAuthenticatedSession('sk-routerai-session-key-0001');
      polzaAuth.debugAuthenticatedSession('pza-polza-session-key-0001');

      await expectLater(
        ChatService()
            .sendMessage(
              baseUrl: RouterAiAuthService.routeraiBaseUrl,
              apiKey: 'sk-routerai-session-key-0001',
              model: 'deepseek/deepseek-chat',
              messages: const [
                {'role': 'user', 'content': 'привет'},
              ],
              stream: false,
            )
            .toList(),
        throwsA(isA<ChatServiceException>()),
      );

      expect(
        routerAiAuth.isAuthenticated,
        isFalse,
        reason: '401 при использовании ключа сессии закрывает сессию',
      );
      expect(polzaAuth.isAuthenticated, isTrue);
    });
  });
}

// ---------- Фейковый HTTP-клиент (HttpOverrides) ----------

class _A22HttpOverrides extends HttpOverrides {
  final _A22HttpClient client;

  _A22HttpOverrides(this.client);

  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

/// Фейковый HttpClient: любые запросы получают ответ 401 с JSON-ошибкой.
class _A22HttpClient implements HttpClient {
  final List<_A22Request> requests = <_A22Request>[];

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = _A22Request(method, url);
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// HttpHeaders, копящий заголовки в нижнем регистре.
class _A22HttpHeaders implements HttpHeaders {
  final Map<String, String> _values = <String, String>{};

  String? headerValue(String name) => _values[name.toLowerCase()];

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = value.toString();
  }

  @override
  void addAll(Map<String, Object> headers) {
    headers.forEach((String name, Object value) {
      _values[name.toLowerCase()] = value.toString();
    });
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = value.toString();
  }

  @override
  void operator []=(String name, Object value) {
    _values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => _values[name.toLowerCase()];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _A22Request implements HttpClientRequest {
  final String method;
  final Uri uri;
  final _A22HttpHeaders headers = _A22HttpHeaders();
  final BytesBuilder _body = BytesBuilder();

  _A22Request(this.method, this.uri);

  @override
  void add(List<int> data) => _body.add(data);

  @override
  Future addStream(Stream<List<int>> stream) => stream.forEach(_body.add);

  @override
  void write(Object? obj) => add(utf8.encode(obj.toString()));

  @override
  void writeln([Object? obj = '']) {
    write(obj);
    add(utf8.encode('\n'));
  }

  @override
  Future<HttpClientResponse> close() async {
    return _A22Response(
      401,
      '{"error":{"message":"invalid api key"}}',
      headers,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _A22Response extends Stream<List<int>> implements HttpClientResponse {
  final int statusCode;
  final String body;
  final _A22HttpHeaders headers;

  _A22Response(this.statusCode, this.body, this.headers);

  @override
  int get contentLength => utf8.encode(body).length;

  @override
  String get reasonPhrase => 'Unauthorized';

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => true;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  X509Certificate? get certificate => null;

  @override
  HttpConnectionInfo? get connectionInfo => null;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(utf8.encode(body)).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
