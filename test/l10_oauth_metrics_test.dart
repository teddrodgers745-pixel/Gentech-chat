// Copyright (c) 2026 Minkail. All rights reserved.

// L10-oauth-account-metrics: живые тесты карточек OAuth-аккаунтов.
//
// L10-OAUTH-T-UNSIGNED: до входа обе карточки показывают имя провайдера
// внутри карточки, «Баланс», «Лимит», «Войдите»; нет PKCE, плиток
// «Статус»/«Ключ» и внешних заголовков.
// L10-OAUTH-T-METRICS: Polza получает баланс/лимит документированными
// GET-запросами /api/v2/balance и /api/v1/key с Bearer-ключом, без тела;
// UI показывает только возвращённые значения и валюту.
// L10-OAUTH-T-UNKNOWN: 403/отсутствие полей даёт «Недоступно» (не 0 и не
// «Без ограничений»), каталог моделей обновляется независимо. L11:
// RouterAI получает баланс/лимит из /credits и /key; их ошибка даёт
// «Недоступно» без ложного нуля.
// L10-OAUTH-T-KEEP: обе сессии активны — effectiveConfig() и модель
// следуют выбранному пользователем провайдеру.
//
// L10-oauth-account-metrics-heal2 (лог CI run 49362521543, шаг 10 Run
// tests: единственное падение — L10-OAUTH-T-UNKNOWN, строка 513:
// «Expected: null / Actual: <75.5>» — в тесте с 403 на баланс пришёл
// баланс 75.5 из предыдущего теста METRICS). Причина — межтестовая
// утечка фейкового HTTP: Dio (PolzaAuthService._dio) и package:http
// кэшируют созданный HttpClient. HttpOverrides.global меняется между
// тестами, но уже закэшированный в Dio клиент ПЕРВОГО теста продолжает
// отвечать лямбдой METRICS (available 75.5). Минимальный тестовый фикс:
// _FakeHttpClient читает общий активный responder (_activeResponder) и
// пишет в общий журнал (_activeRequests); конструктор каждого тестового
// фейка переключает responder и очищает журнал. Тот же активный
// responder используют и закэшированные Dio, и package:http-клиенты.
// Продакшен не менялся, проверяемые утверждения не ослаблены.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/auth/polza_auth_service.dart';
import '../lib/core/auth/routerai_auth_service.dart';
import '../lib/core/catalog/provider_catalog_service.dart';
import '../lib/screens/settings_screen.dart';
import '../lib/widgets/polza_auth_section.dart';
import '../lib/widgets/routerai_auth_section.dart';

// ---------- фейковый HTTP-слой (Dio + package:http) ----------

class _Reply {
  final int status;
  final String body;
  const _Reply(this.status, this.body);
}

typedef _Responder = _Reply Function(_FakeRequest request);

class _FakeHeaders implements HttpHeaders {
  final Map<String, String> _values = <String, String>{};

  @override
  String? value(String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = '$value';
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = '$value';
  }

  @override
  void remove(String name, Object value) {
    _values.remove(name.toLowerCase());
  }

  @override
  void removeAll(String name) {
    _values.remove(name.toLowerCase());
  }

  @override
  void clear() {
    _values.clear();
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach((name, value) => action(name, <String>[value]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  final int statusCode;
  final String body;
  final _FakeHeaders _headers = _FakeHeaders();

  _FakeResponse(this.statusCode, this.body) {
    _headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    _headers.set(
      HttpHeaders.contentLengthHeader,
      utf8.encode(body).length.toString(),
    );
  }

  @override
  HttpHeaders get headers => _headers;

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => true;

  @override
  int get contentLength => utf8.encode(body).length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final controller = StreamController<List<int>>();
    controller.add(utf8.encode(body));
    controller.close();
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._client, this.method, this.uri);

  final _FakeHttpClient _client;
  final String method;
  final Uri uri;
  final _FakeHeaders _headers = _FakeHeaders();
  final List<int> bodyBytes = <int>[];
  final Completer<HttpClientResponse> _done =
      Completer<HttpClientResponse>();

  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;
  @override
  int contentLength = 0;
  @override
  bool bufferOutput = true;

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() {
    if (!_done.isCompleted) {
      final reply = _client._respond(this);
      _done.complete(_FakeResponse(reply.status, reply.body));
    }
    return _done.future;
  }

  @override
  Future<HttpClientResponse> get done => _done.future;

  @override
  void add(List<int> data) {
    bodyBytes.addAll(data);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      bodyBytes.addAll(chunk);
    }
  }

  @override
  void write(Object? object) {
    if (object != null) bodyBytes.addAll(utf8.encode(object.toString()));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// L10-oauth-account-metrics-heal2: Dio и package:http кэшируют созданный
// HttpClient внутри своих адаптеров/клиентов. Поскольку между тестами
// HttpOverrides.global заменяется, закэшированный клиент прошлого теста
// продолжал отвечать старой лямбдой. Общий активный responder и журнал
// запросов устраняют утечку: любой закэшированный _FakeHttpClient при
// запросе читает ТЕКУЩИЙ responder, а новый конструктор фейка в каждом
// тесте переключает responder и очищает журнал.
_Responder? _activeResponder;
final List<_FakeRequest> _activeRequests = <_FakeRequest>[];

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(_Responder responder) {
    _activeResponder = responder;
    _activeRequests.clear();
  }

  List<_FakeRequest> get requests => _activeRequests;

  _Reply _respond(_FakeRequest request) {
    final responder = _activeResponder;
    if (responder == null) {
      return const _Reply(404, '{"error":"no active responder"}');
    }
    return responder(request);
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final req = _FakeRequest(this, method, url);
    _activeRequests.add(req);
    return req;
  }

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  String? userAgent;

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpOverrides extends HttpOverrides {
  _FakeHttpOverrides(this.client);

  final _FakeHttpClient client;

  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

void _installOverrides(_FakeHttpClient client) {
  HttpOverrides.global = _FakeHttpOverrides(client);
  addTearDown(() {
    HttpOverrides.global = null;
  });
}

// ---------- помощники ----------

_Reply _json(int status, Map<String, dynamic> body) =>
    _Reply(status, jsonEncode(body));

String _modelsBody(List<String> ids) => jsonEncode(<String, dynamic>{
      'data': <Map<String, dynamic>>[
        for (final id in ids) <String, dynamic>{'id': id, 'name': id},
      ],
    });

_Reply _modelsReply(List<String> ids) =>
    _Reply(200, _modelsBody(ids));

void _useTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _settle(WidgetTester tester, {int steps = 12}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder _inCard(String cardKey, String text) => find.descendant(
      of: find.byKey(ValueKey<String>(cardKey)),
      matching: find.text(text),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    polzaAuth.debugResetSession();
    routerAiAuth.debugResetSession();
    presets.clearActive();
    settings.setConnection(key: '', mdl: '');
    await Future<void>.delayed(Duration.zero);
  });

  testWidgets('L10-OAUTH-T-UNSIGNED: до входа обе карточки показывают '
      'Баланс/Лимит/Войдите без PKCE, Статуса, Ключа и заголовков',
      (tester) async {
    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // L66-settings-sections: карточки подключений — в разделе
    // «Подключения» хаба настроек.
    await tester.tap(
      find.byKey(const ValueKey<String>('settings_section_connections')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    for (final entry in const <String, String>{
      'polza_auth_card': 'Polza AI',
      'routerai_auth_card': 'RouterAI',
    }.entries) {
      final card = find.byKey(ValueKey<String>(entry.key));
      expect(card, findsOneWidget);
      expect(_inCard(entry.key, entry.value), findsOneWidget,
          reason: 'имя провайдера должно быть внутри карточки');
      expect(_inCard(entry.key, 'Баланс'), findsOneWidget);
      expect(_inCard(entry.key, 'Лимит'), findsOneWidget);
      expect(_inCard(entry.key, 'Войдите'), findsNWidgets(2),
          reason: 'до входа и баланс, и лимит — «Войдите»');
      expect(_inCard(entry.key, 'OAuth 2.0 PKCE'), findsNothing);
      expect(_inCard(entry.key, 'Статус'), findsNothing);
      expect(_inCard(entry.key, 'Ключ'), findsNothing);
    }

    // Внешних заголовков провайдеров над OAuth нет.
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_polza')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_routerai')),
      findsNothing,
    );
    expect(find.text('POLZA AI'), findsNothing);
    expect(find.text('ROUTERAI'), findsNothing);

    // Кнопки входа остались на месте.
    expect(find.text('Войти через Polza'), findsOneWidget);
    expect(find.text('Войти через RouterAI'), findsOneWidget);
  });

  testWidgets('L10-OAUTH-T-METRICS: Polza запрашивает баланс и лимит '
      'документированными GET с Bearer и показывает значения и валюту',
      (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'polza.ai') {
        if (req.uri.path == '/api/v2/balance') {
          return _json(200, <String, dynamic>{
            'amount': '1000.00000000',
            'available': '75.50000000',
            'reservedAmount': '0.00000000',
            'spentAmount': '845.30000000',
            'updatedAt': '2026-12-12T12:00:00.000Z',
          });
        }
        if (req.uri.path == '/api/v1/key') {
          return _json(200, <String, dynamic>{
            'creator_user_id': 'usr_l10',
            'label': 'pza_AbCd••••••••XyZ123',
            'limit': 1000,
            'limit_remaining': 800,
            'limit_reset': 'monthly',
            'usage': 200,
            'usage_daily': 1,
            'usage_weekly': 2,
            'usage_monthly': 200,
          });
        }
        if (req.uri.path == '/api/auth/userinfo') {
          return _json(200, <String, dynamic>{
            'id': 'usr_l10',
            'name': 'Test User',
            'email': 'test@example.com',
          });
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['model-ui']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const token = 'pza_l10_metrics_token_123456';
    polzaAuth.debugAuthenticatedSession(token);
    await tester.runAsync(() => polzaAuth.refreshAccountStatus());

    final acc = polzaAuth.account!;
    expect(acc.balance, 75.5);
    expect(acc.currency, 'RUB');
    expect(acc.creditLimit, 1000);
    expect(acc.limitRemaining, 800);
    expect(acc.remainingLimit, 800);

    final balanceReqs = fake.requests
        .where((r) =>
            r.uri.host == 'polza.ai' &&
            r.uri.path == '/api/v2/balance')
        .toList();
    final keyReqs = fake.requests
        .where((r) =>
            r.uri.host == 'polza.ai' && r.uri.path == '/api/v1/key')
        .toList();
    expect(balanceReqs, hasLength(1));
    expect(keyReqs, hasLength(1));

    final balanceReq = balanceReqs.single;
    expect(balanceReq.uri.toString(), PolzaAuthService.polzaBalanceV2Endpoint);
    expect(balanceReq.method, 'GET');
    expect(balanceReq.headers.value('authorization'), 'Bearer $token');
    expect(balanceReq.bodyBytes, isEmpty);

    final keyReq = keyReqs.single;
    expect(keyReq.uri.toString(), PolzaAuthService.polzaKeyEndpoint);
    expect(keyReq.method, 'GET');
    expect(keyReq.headers.value('authorization'), 'Bearer $token');
    expect(keyReq.bodyBytes, isEmpty);

    // Баланс/лимит не сохраняются в кэш аккаунта как вечная истина.
    final json = acc.toJson();
    expect(json.containsKey('balance'), isFalse);
    expect(json.containsKey('creditLimit'), isFalse);
    expect(json.containsKey('limitRemaining'), isFalse);
    expect(json.containsKey('usedCredits'), isFalse);
    expect(json.containsKey('rateLimitRpm'), isFalse);
    final cached = PolzaAccountInfo.fromJson(<String, dynamic>{
      ...json,
      'balance': 999.0,
      'creditLimit': 5000.0,
      'usedCredits': 10.0,
      'rateLimitRpm': 60,
    });
    expect(cached.balance, isNull);
    expect(cached.creditLimit, isNull);
    expect(cached.usedCredits, isNull);
    expect(cached.rateLimitRpm, isNull);

    // UI: только возвращённые значения и валюта.
    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: PolzaAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('polza_auth_card', 'Polza AI'), findsOneWidget);
    expect(_inCard('polza_auth_card', 'Баланс'), findsOneWidget);
    expect(_inCard('polza_auth_card', 'Лимит'), findsOneWidget);
    expect(_inCard('polza_auth_card', '75.50 ₽'), findsOneWidget);
    expect(
      _inCard('polza_auth_card', 'Осталось 800.00 ₽ из 1000.00 ₽'),
      findsOneWidget,
    );
    expect(_inCard('polza_auth_card', 'test@example.com'), findsOneWidget);
    expect(_inCard('polza_auth_card', 'Ключ'), findsNothing);
    expect(_inCard('polza_auth_card', 'Статус'), findsNothing);
    expect(_inCard('polza_auth_card', 'OAuth 2.0 PKCE'), findsNothing);
    expect(_inCard('polza_auth_card', 'Без ограничений'), findsNothing);
    expect(_inCard('polza_auth_card', 'Доступен'), findsNothing);
    expect(find.textContaining('pza_l10_metrics_token'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('L10-OAUTH-T-UNKNOWN: 403/нет полей даёт Недоступно, '
      'каталог независим; RouterAI /credits и /key при 404 дают Недоступно',
      (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'polza.ai') {
        if (req.uri.path == '/api/v2/balance') {
          return _json(403, <String, dynamic>{'error': 'forbidden'});
        }
        if (req.uri.path == '/api/v1/key') {
          // Лимит не возвращён (нет полей limit/limit_remaining).
          return _json(200, <String, dynamic>{
            'creator_user_id': 'usr_l10',
            'usage': 5,
          });
        }
        if (req.uri.path == '/api/auth/userinfo') {
          return _json(200, <String, dynamic>{
            'id': 'usr_l10',
            'name': 'Unknown Metrics',
            'email': 'unknown@example.com',
          });
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['polza-model']);
        }
      }
      if (req.uri.host == 'routerai.ru') {
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['router-model']);
        }
      }
      if (req.uri.host == 'catalog.example.com') {
        if (req.uri.path.endsWith('/models')) {
          return _modelsReply(const <String>['catalog-model']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const pTok = 'pza_l10_unknown_token_123456';
    polzaAuth.debugAuthenticatedSession(pTok);
    await tester.runAsync(() => polzaAuth.refreshAccountStatus());
    expect(polzaAuth.account?.balance, isNull);
    expect(polzaAuth.account?.creditLimit, isNull);
    expect(polzaAuth.account?.limitRemaining, isNull);

    // Каталог моделей обновляется независимо от недоступных метрик.
    final catalog = ProviderCatalogService();
    var entries = 0;
    String? catalogError;
    await tester.runAsync(() async {
      final r = await catalog.sync(
        const CatalogConnection(
          id: 'l10-cat-independent',
          baseUrl: 'https://catalog.example.com/api/v1',
          apiKey: 'sk-l10-catalog',
        ),
        force: true,
      );
      entries = r.entries.length;
      catalogError = r.error;
    });
    expect(catalogError, isNull);
    expect(entries, greaterThan(0));

    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: PolzaAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('polza_auth_card', 'Недоступно'), findsNWidgets(2));
    expect(_inCard('polza_auth_card', 'Без ограничений'), findsNothing);
    expect(_inCard('polza_auth_card', 'Доступен'), findsNothing);
    expect(_inCard('polza_auth_card', '0.00 ₽'), findsNothing);
    expect(_inCard('polza_auth_card', 'Войдите'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // RouterAI: сначала запросы сервиса аккаунта, затем каталог панели.
    fake.requests.clear();
    const rTok = 'sk-l10_unknown_router_token_123456';
    routerAiAuth.debugAuthenticatedSession(rTok);
    await tester.runAsync(() => routerAiAuth.refreshAccountStatus());

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: RouterAiAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('routerai_auth_card', 'RouterAI'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'Баланс'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'Лимит'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'Недоступно'), findsNWidgets(2));
    expect(_inCard('routerai_auth_card', 'Войдите'), findsNothing);
    expect(_inCard('routerai_auth_card', 'Без ограничений'), findsNothing);
    expect(_inCard('routerai_auth_card', '0.00 ₽'), findsNothing);

    final rReqs = fake.requests
        .where((r) => r.uri.host == 'routerai.ru')
        .toList();
    expect(rReqs, isNotEmpty);
    final creditsReqs = rReqs
        .where((r) => r.uri.path == '/api/v1/credits')
        .toList();
    final keyReqs = rReqs
        .where((r) => r.uri.path == '/api/v1/key')
        .toList();
    expect(creditsReqs, isNotEmpty);
    expect(keyReqs, isNotEmpty);
    for (final r in <_FakeRequest>[...creditsReqs, ...keyReqs]) {
      expect(r.method, 'GET');
      expect(r.bodyBytes, isEmpty);
      expect(r.headers.value('authorization'), 'Bearer $rTok');
    }
    expect(rReqs.every((r) => r.method == 'GET'), isTrue);
    expect(rReqs.any((r) => r.uri.path.contains('balance')), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('L10-OAUTH-T-KEEP: обе сессии активны — effectiveConfig и модель '
      'следуют выбранному провайдеру', () async {
    const polzaToken = 'pza_keep_token_123456';
    const routerToken = 'sk-keep_router_token_123456';
    const model = 'keep/model-1';

    polzaAuth.debugAuthenticatedSession(polzaToken);
    routerAiAuth.debugAuthenticatedSession(routerToken);

    settings.setConnection(
      url: PolzaAuthService.polzaBaseUrl,
      key: polzaToken,
      mdl: model,
    );
    var cfg = effectiveConfig();
    expect(cfg.baseUrl.trim(), PolzaAuthService.polzaBaseUrl);
    expect(cfg.apiKey.trim(), polzaToken);
    expect(cfg.model.trim(), model);

    routerAiAuth.applyToSettings();
    await Future<void>.delayed(Duration.zero);
    cfg = effectiveConfig();
    expect(cfg.baseUrl.trim(), RouterAiAuthService.routeraiBaseUrl);
    expect(cfg.apiKey.trim(), routerToken);
    expect(cfg.model.trim(), model,
        reason: 'смена провайдера не должна сбрасывать выбранную модель');
    expect(polzaAuth.accessToken, polzaToken);
    expect(routerAiAuth.accessToken, routerToken);

    polzaAuth.applyToSettings();
    await Future<void>.delayed(Duration.zero);
    cfg = effectiveConfig();
    expect(cfg.baseUrl.trim(), PolzaAuthService.polzaBaseUrl);
    expect(cfg.apiKey.trim(), polzaToken);
    expect(cfg.model.trim(), model);
  });

  // ---------- L11-routerai-balance: баланс и лимит RouterAI ----------

  testWidgets('L11-BAL-T-CREDITS: /credits отдаёт credits=71.0023 — '
      'карточка RouterAI показывает 71.00 ₽', (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'routerai.ru') {
        if (req.uri.path == '/api/v1/credits') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{'credits': 71.0023},
          });
        }
        if (req.uri.path == '/api/v1/key') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{
              'usage': 0,
              'limit': 0.0,
              'limit_reset': 'monthly',
              'limit_remaining': -1.0,
              'usage_monthly': 0,
            },
          });
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['router-model']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const token = 'sk-l11_credits_token_123456';
    routerAiAuth.debugAuthenticatedSession(token);
    await tester.runAsync(() => routerAiAuth.refreshAccountStatus());

    final acc = routerAiAuth.account!;
    expect(acc.balance, closeTo(71.0023, 0.000001));
    expect(acc.currency, 'RUB');
    expect(acc.creditLimit, 0.0);
    expect(acc.limitRemaining, isNull);

    final creditsReq = fake.requests.firstWhere(
      (r) => r.uri.host == 'routerai.ru' && r.uri.path == '/api/v1/credits',
    );
    expect(creditsReq.method, 'GET');
    expect(creditsReq.headers.value('authorization'), 'Bearer $token');
    expect(creditsReq.bodyBytes, isEmpty);

    final keyReq = fake.requests.firstWhere(
      (r) => r.uri.host == 'routerai.ru' && r.uri.path == '/api/v1/key',
    );
    expect(keyReq.method, 'GET');
    expect(keyReq.headers.value('authorization'), 'Bearer $token');
    expect(keyReq.bodyBytes, isEmpty);

    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: RouterAiAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('routerai_auth_card', '71.00 ₽'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'без лимита'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'Недоступно'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('L11-BAL-T-NOLIMIT: limit=0 и отрицательный limit_remaining '
      'показывают без лимита и не показывают отрицательных чисел',
      (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'routerai.ru') {
        if (req.uri.path == '/api/v1/credits') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{'credits': 5.5},
          });
        }
        if (req.uri.path == '/api/v1/key') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{
              'usage': 12.5,
              'limit': 0.0,
              'limit_reset': 'monthly',
              'limit_remaining': -42.5,
              'usage_monthly': 12.5,
            },
          });
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['router-model']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const token = 'sk-l11_nolimit_token_123456';
    routerAiAuth.debugAuthenticatedSession(token);
    await tester.runAsync(() => routerAiAuth.refreshAccountStatus());

    final acc = routerAiAuth.account!;
    expect(acc.balance, closeTo(5.5, 0.000001));
    expect(acc.creditLimit, 0.0);
    expect(acc.limitRemaining, isNull,
        reason: 'отрицательный limit_remaining при limit=0 не хранится');
    expect(acc.hasNoLimit, isTrue);
    expect(acc.remainingLimit, isNull);
    expect(acc.usageMonthly, closeTo(12.5, 0.000001));

    // Баланс/лимит не кэшируются как истина между запусками.
    final persisted = acc.toJson();
    expect(persisted.containsKey('balance'), isFalse);
    expect(persisted.containsKey('creditLimit'), isFalse);
    expect(persisted.containsKey('limitRemaining'), isFalse);
    expect(persisted.containsKey('usageMonthly'), isFalse);
    final restored = RouterAiAccountInfo.fromJson(<String, dynamic>{
      ...persisted,
      'balance': 999.0,
      'creditLimit': 5000.0,
      'limitRemaining': -10.0,
    });
    expect(restored.balance, isNull);
    expect(restored.creditLimit, isNull);
    expect(restored.limitRemaining, isNull);

    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: RouterAiAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('routerai_auth_card', '5.50 ₽'), findsOneWidget);
    expect(_inCard('routerai_auth_card', 'без лимита'), findsOneWidget);
    expect(_inCard('routerai_auth_card', '-42.50 ₽'), findsNothing);
    expect(find.textContaining('-42.50'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('L11-BAL-T-LIMIT: limit=100 и usage_monthly=6.97 — '
      'лимит показан, остаток не отрицательный', (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'routerai.ru') {
        if (req.uri.path == '/api/v1/credits') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{'credits': 50.0},
          });
        }
        if (req.uri.path == '/api/v1/key') {
          return _json(200, <String, dynamic>{
            'data': <String, dynamic>{
              'usage': 6.97,
              'limit': 100.0,
              'limit_reset': 'monthly',
              'limit_remaining': 93.03,
              'usage_monthly': 6.97,
            },
          });
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['router-model']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const token = 'sk-l11_limit_token_123456';
    routerAiAuth.debugAuthenticatedSession(token);
    await tester.runAsync(() => routerAiAuth.refreshAccountStatus());

    final acc = routerAiAuth.account!;
    expect(acc.balance, closeTo(50.0, 0.000001));
    expect(acc.creditLimit, 100.0);
    expect(acc.limitRemaining, closeTo(93.03, 0.000001));
    expect(acc.remainingLimit, closeTo(93.03, 0.000001));
    expect(acc.remainingLimit! >= 0, isTrue);
    expect(acc.limitReset, 'monthly');

    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: RouterAiAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('routerai_auth_card', '50.00 ₽'), findsOneWidget);
    expect(
      _inCard('routerai_auth_card', 'Осталось 93.03 ₽ из 100.00 ₽'),
      findsOneWidget,
    );
    expect(_inCard('routerai_auth_card', '-'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('L11-BAL-T-ERROR: 401 на /credits и /key даёт Недоступно, '
      'приложение не падает', (tester) async {
    final fake = _FakeHttpClient((req) {
      if (req.uri.host == 'routerai.ru') {
        if (req.uri.path == '/api/v1/credits') {
          return _json(401, <String, dynamic>{'error': 'unauthorized'});
        }
        if (req.uri.path == '/api/v1/key') {
          return _json(401, <String, dynamic>{'error': 'unauthorized'});
        }
        if (req.uri.path == '/api/v1/models') {
          return _modelsReply(const <String>['router-model']);
        }
      }
      return _json(404, <String, dynamic>{'error': 'not found'});
    });
    _installOverrides(fake);

    const token = 'sk-l11_error_token_123456';
    routerAiAuth.debugAuthenticatedSession(token);
    await tester.runAsync(() => routerAiAuth.refreshAccountStatus());

    expect(routerAiAuth.isAuthenticated, isTrue,
        reason: '401 на метриках не должен ронять сессию');
    final acc = routerAiAuth.account;
    expect(acc, isNotNull);
    expect(acc!.balance, isNull);
    expect(acc.creditLimit, isNull);
    expect(acc.limitRemaining, isNull);

    _useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: RouterAiAuthSection()),
      ),
    ));
    await _settle(tester);

    expect(_inCard('routerai_auth_card', 'Недоступно'), findsNWidgets(2));
    expect(_inCard('routerai_auth_card', '0.00 ₽'), findsNothing);
    expect(_inCard('routerai_auth_card', 'без лимита'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
