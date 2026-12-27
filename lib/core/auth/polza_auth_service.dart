// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_state.dart';
import '../catalog/provider_catalog_service.dart';
import '../errors/friendly_error.dart';
import '../security/endpoint_policy.dart';
import '../security/secure_secret_store.dart';
import '../storage.dart';

/// Глобальный экземпляр сервиса авторизации Polza AI.
final PolzaAuthService polzaAuth = PolzaAuthService();

/// Состояния процесса авторизации Polza AI.
enum PolzaAuthStatus { unauthenticated, authenticating, authenticated, error }

/// Профиль, баланс и лимиты авторизованного пользователя Polza AI.
///
/// L10-oauth-account-metrics: метрики (баланс, лимит, расход) — это
/// данные текущего сетевого ответа, а не вечная истина. В хранилище
/// сохраняется только профиль; метрики всегда перечитываются запросом.
class PolzaAccountInfo {
  final String userId;
  final String email;
  final String label;
  final double? balance;
  final String currency;
  final double? creditLimit;

  /// Лимит_remaining из GET /v1/key: сколько осталось до лимита.
  /// null означает, что сервер это поле не вернул (или лимит не задан).
  final double? limitRemaining;
  final double? usedCredits;
  final int? rateLimitRpm;
  final DateTime updatedAt;

  const PolzaAccountInfo({
    this.userId = '',
    this.email = '',
    this.label = 'Polza AI Аккаунт',
    this.balance,
    this.currency = 'RUB',
    this.creditLimit,
    this.limitRemaining,
    this.usedCredits,
    this.rateLimitRpm,
    required this.updatedAt,
  });

  double? get remainingLimit {
    final limit = creditLimit;
    if (limit == null) return null;
    final remaining = limitRemaining;
    if (remaining != null) return remaining;
    final used = usedCredits;
    if (used == null) return limit;
    return (limit - used).clamp(0.0, double.infinity).toDouble();
  }

  /// L10-oauth-account-metrics: в кэш попадает только профиль.
  /// Баланс/лимит/расход не сохраняются как «вечная истина» и не
  /// переживают перезапуск или смену аккаунта.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'userId': userId,
        'email': email,
        'label': _safeLabel(label),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory PolzaAccountInfo.fromJson(Map<String, dynamic> json) {
    // L10-oauth-account-metrics: старые кэши могли содержать баланс и
    // лимит — игнорируем их: при чтении метрики всегда null, пока не
    // придёт свежий ответ сервера.
    final rawLabel = (json['label'] ?? '').toString();
    return PolzaAccountInfo(
      userId: (json['userId'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      label: _safeLabel(rawLabel),
      balance: null,
      currency: 'RUB',
      creditLimit: null,
      limitRemaining: null,
      usedCredits: null,
      rateLimitRpm: null,
      updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  /// label из /v1/key — это маскированный ключ. Маскированную копию
  /// ключа не храним и не показываем.
  static String _safeLabel(String value) {
    final v = value.trim();
    if (v.isEmpty || v.startsWith('pza_') || v.startsWith('sk-')) {
      return 'Polza AI Аккаунт';
    }
    return v;
  }

  static double? _toDouble(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
    return null;
  }
}

/// Параметры рукопожатия OAuth 2.0 PKCE (RFC 7636).
class PkcePair {
  final String codeVerifier;
  final String codeChallenge;
  final String state;

  const PkcePair({
    required this.codeVerifier,
    required this.codeChallenge,
    required this.state,
  });

  /// code_verifier: 64 случайных байта -> base64url без паддинга (86
  /// символов [A-Za-z0-9-_], допустимо 43-128). state: 16 случайных
  /// байта. code_challenge: BASE64URL(SHA256(ASCII(verifier))).
  static PkcePair generate() {
    final rnd = Random.secure();
    final verifierBytes = List<int>.generate(64, (_) => rnd.nextInt(256));
    final stateBytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    final verifier = _b64u(verifierBytes);
    final state = _b64u(stateBytes);
    final digest = sha256.convert(ascii.encode(verifier)).bytes;
    return PkcePair(
      codeVerifier: verifier,
      codeChallenge: _b64u(digest),
      state: state,
    );
  }

  static String _b64u(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');
}

/// Хранилище OAuth-ключа Polza AI и кэша профиля.
class SecureTokenStore {
  static const String _kAccessKey = 'polza_secure_access_token_v1';
  static const String _kAccountKey = 'polza_account_info_v1';

  /// L49-A: токен — только Android Keystore. Legacy plain-ключ
  /// удаляется; при недоступном Keystore токен живёт в памяти
  /// процесса, а не возвращается в plain SharedPreferences.
  Future<void> saveTokens({required String accessToken}) async {
    await secureSecrets.writeVerified(SecretNames.polzaToken, accessToken);
    await storage.remove(_kAccessKey);
  }

  /// L49-A: legacy plain-токен мигрирует в Keystore и plain-копия
  /// удаляется всегда (L50: файл настроек входит в Android Backup); явный пустой legacy
  /// (старый logout писал '') очищает и Keystore. Токен валиден
  /// только в форме pza_...: прочее содержимое стирается.
  Future<String?> readAccessToken() async {
    if (storage.containsKey(_kAccessKey)) {
      final legacy = await storage.getString(_kAccessKey) ?? '';
      if (legacy.isEmpty) {
        await secureSecrets.delete(SecretNames.polzaToken);
        await storage.remove(_kAccessKey);
        return null;
      }
      if (!legacy.startsWith('pza_')) {
        await secureSecrets.delete(SecretNames.polzaToken);
        await storage.remove(_kAccessKey);
        return null;
      }
      final migrated = await secureSecrets.migrateLegacy(
        name: SecretNames.polzaToken,
        legacyValue: legacy,
        deleteLegacy: () => storage.remove(_kAccessKey),
      );
      return migrated ?? legacy;
    }
    final raw = await secureSecrets.read(SecretNames.polzaToken);
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith('pza_')) {
      await secureSecrets.delete(SecretNames.polzaToken);
      return null;
    }
    return raw;
  }

  Future<void> saveAccount(PolzaAccountInfo info) =>
      storage.setString(_kAccountKey, jsonEncode(info.toJson()));

  Future<PolzaAccountInfo?> readAccount() async {
    final raw = await storage.getString(_kAccountKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return PolzaAccountInfo.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() async {
    await secureSecrets.delete(SecretNames.polzaToken);
    await storage.remove(_kAccessKey);
    await storage.setString(_kAccountKey, '');
  }
}

/// Сервис авторизации через Polza AI по OAuth 2.0 PKCE.
class PolzaAuthService extends ChangeNotifier {
  static const String polzaBaseUrl = 'https://polza.ai/api/v1';
  static const String polzaAuthEndpoint = 'https://polza.ai/api/auth/authorize';
  static const String polzaTokenEndpoint = 'https://polza.ai/api/auth/token';
  static const String polzaBillingUrl = 'https://polza.ai/dashboard/billing';
  static const String defaultModel = 'deepseek/deepseek-chat';

  /// Документированный эндпоинт баланса (v2): GET /api/v2/balance.
  /// `amount` — полный кошелёк организации, `available` — «сколько можно
  /// потратить» (см. api-reference/other/balance-v2.md).
  static const String polzaBalanceV2Endpoint =
      'https://polza.ai/api/v2/balance';

  /// Документированный эндпоинт лимита/расхода ключа: GET /api/v1/key.
  /// Ответ без обёртки `data` (см. api-reference/other/key.md).
  static const String polzaKeyEndpoint = 'https://polza.ai/api/v1/key';

  /// Документированный эндпоинт профиля пользователя (OAuth PKCE):
  /// GET /api/auth/userinfo -> {id, name, email} (см. gaidy/oauth-pkce.md).
  static const String polzaUserinfoEndpoint =
      'https://polza.ai/api/auth/userinfo';

  /// Имя приложения, которое Polza ожидает в параметре app_name.
  static const String appName = 'GenTech Chat';

  /// Ключи OAuth-отладки; их читает секция PolzaAuthSection.
  static const String debugRawKey = 'polza_oauth_debug_raw';
  static const String debugParsedKey = 'polza_oauth_debug_parsed';
  static const String debugErrorKey = 'polza_oauth_debug_error';

  final SecureTokenStore _tokenStore = SecureTokenStore();
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  PolzaAuthStatus _status = PolzaAuthStatus.unauthenticated;
  String? _accessToken;
  PolzaAccountInfo? _account;
  String? _errorMessage;
  FriendlyError? _lastError;
  bool _loadingBalance = false;

  /// L10-oauth-account-metrics: версия аккаунта. Любая смена сессии
  /// (вход, выход, сброс) увеличивает её, поэтому ответ старого запроса
  /// не может перезаписать метрики нового аккаунта.
  int _accountVersion = 0;

  PkcePair? _pendingPkce;
  String? _pendingRedirectUri;
  HttpServer? _loopbackServer;
  Timer? _timeoutTimer;
  bool _isExchanging = false;

  PolzaAuthStatus get status => _status;

  String get accessToken => _accessToken ?? '';

  bool get isAuthenticated =>
      _status == PolzaAuthStatus.authenticated &&
      (_accessToken != null && _accessToken!.isNotEmpty);
  bool get isAuthenticating => _status == PolzaAuthStatus.authenticating;
  bool get isLoadingBalance => _loadingBalance;
  PolzaAccountInfo? get account => _account;
  String? get errorMessage => _errorMessage;

  /// L10-friendly-errors: безопасная и диагностическая части ошибки.
  FriendlyError? get lastError => _lastError;
  String? get errorDiagnostic => _lastError?.diagnostic;
  bool get canRetryError => _lastError?.retryable ?? false;

  /// Маскированное представление токена (для служебных нужд; в UI
  /// L10-oauth-account-metrics ключ больше не выводится).
  String get maskedToken {
    final t = _accessToken ?? '';
    if (t.isEmpty) return '';
    if (t.length <= 10) return '••••••••';
    final prefix = t.substring(0, min(7, t.length));
    final suffix = t.substring(t.length - 4);
    return '$prefix••••$suffix';
  }

  /// Алиас: запуск входа в один клик.
  Future<void> login() => startOAuthPkceFlow();

  /// L10-friendly-errors: повтор входа ВСЕГДА новым PKCE-flow.
  /// Одноразовый authorization_code не переиспользуется.
  Future<void> retryAuthFlow() async {
    _errorMessage = null;
    _lastError = null;
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    await startOAuthPkceFlow();
  }

  /// Восстановление сессии при старте приложения.
  Future<void> load() async {
    try {
      final token = await _tokenStore.readAccessToken();
      final cached = await _tokenStore.readAccount();
      _accessToken = token;

      if (token == null || token.isEmpty) {
        _account = null;
        _status = PolzaAuthStatus.unauthenticated;
        await _tokenStore.clear();
        notifyListeners();
        return;
      }

      _account = cached;
      _status = PolzaAuthStatus.authenticated;

      // L10-oauth-account-metrics: перезаписываем старый кэш профилем
      // без метрик — остатки баланса/лимита из прошлых версий удаляются.
      if (_account != null) {
        try {
          await _tokenStore.saveAccount(_account!);
        } catch (_) {}
      }

      if (settings.apiKey.trim().isEmpty) applyToSettings();
      notifyListeners();
      unawaited(refreshAccountStatus());
      _syncCatalog(token);
    } catch (_) {
      _status = PolzaAuthStatus.unauthenticated;
    }
  }

  /// Автозагрузка каталога моделей Polza (providerCatalog.sync):
  /// вызывается при восстановлении сессии на старте приложения и после
  /// успешного OAuth-входа — пользователю не нужно каждый раз нажимать
  /// «Загрузить модели». Ошибки сети игнорируются.
  void _syncCatalog(String token) {
    try {
      unawaited(providerCatalog.sync(
        CatalogConnection(
          id: 'polza',
          baseUrl: polzaBaseUrl,
          apiKey: token,
        ),
        force: true,
      ));
    } catch (_) {}
  }

  /// Запуск входа в один клик.
  Future<void> startOAuthPkceFlow() async {
    if (_accessToken != null && _accessToken!.isNotEmpty) {
      _status = PolzaAuthStatus.authenticated;
      _errorMessage = null;
      _lastError = null;
      notifyListeners();
      return;
    }

    await _stopLoopbackServer();
    _isExchanging = false;
    _errorMessage = null;
    _lastError = null;
    _status = PolzaAuthStatus.authenticating;
    notifyListeners();

    final pkce = PkcePair.generate();
    _pendingPkce = pkce;

    final HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    } catch (e) {
      final f = FriendlyError.local(
        'Не удалось запустить локальный callback-сервер. '
            'Проверьте сеть и повторите.',
        kind: FriendlyErrorKind.network,
        diagnostic: e.toString(),
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return;
    }
    _loopbackServer = server;
    final redirectUri = 'http://127.0.0.1:${server.port}/auth/polza/callback';
    _pendingRedirectUri = redirectUri;

    // Передаем pkce и redirectUri локально в слушатель, чтобы исключить рассинхрон
    unawaited(_listenLoopback(server, pkce, redirectUri));

    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(minutes: 5), () {
      if (_status == PolzaAuthStatus.authenticating) {
        final f = FriendlyError.local(
          'Время ожидания входа в браузере истекло. Попробуйте снова.',
          kind: FriendlyErrorKind.timeout,
          diagnostic: 'oauth waiting timeout',
        );
        cancelAuthFlow(error: f.userMessage, friendly: f);
      }
    });

    final authUri = Uri.parse(polzaAuthEndpoint).replace(
      queryParameters: <String, String>{
        'response_type': 'code',
        'callback_url': redirectUri,
        'code_challenge': pkce.codeChallenge,
        'code_challenge_method': 'S256',
        'state': pkce.state,
        'app_name': appName,
      },
    );

    // L10-friendly-errors: в лог не попадают state/code_challenge/code.
    debugPrint('[PolzaAuth] Opening authorize URL: '
        '${authUri.scheme}://${authUri.host}${authUri.path}');

    try {
      final launched = await launchUrl(
        authUri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        final f = FriendlyError.local(
          'Не удалось открыть браузер для входа.',
          kind: FriendlyErrorKind.unknown,
          retryable: true,
        );
        cancelAuthFlow(error: f.userMessage, friendly: f);
      }
    } catch (_) {
      final f = FriendlyError.local(
        'Ошибка запуска браузера. Проверьте его наличие.',
        kind: FriendlyErrorKind.unknown,
        retryable: true,
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
    }
  }

  Future<void> _listenLoopback(
    HttpServer server,
    PkcePair sessionPkce,
    String sessionRedirectUri,
  ) async {
    final expected = Uri.parse(sessionRedirectUri);
    try {
      await for (final HttpRequest request in server) {
        final uri = request.uri;

        // L49-A: callback принимается только точным GET на
        // зарегистрированный путь loopback-адреса. Всё остальное
        // (favicon, чужие пути, DNS-rebinding с чужим Host) — 404,
        // сессия входа при этом не расходуется.
        final hostHeader = request.headers.host?.toLowerCase() ?? '';
        final hostOk = hostHeader.isEmpty ||
            hostHeader == '127.0.0.1:${expected.port}' ||
            hostHeader == 'localhost:${expected.port}';
        if (request.method != 'GET' || uri.path != expected.path || !hostOk) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          continue;
        }

        final hasAuthParams = uri.queryParameters.containsKey('code') ||
            uri.queryParameters.containsKey('error') ||
            uri.queryParameters.containsKey('key') ||
            uri.queryParameters.containsKey('api_key');
        if (!hasAuthParams) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          continue;
        }

        // Абсолютный callback для точной проверки в handleCallbackUri:
        // request.uri относительный (без хоста и порта).
        final absolute = expected.replace(query: uri.query);
        final stateOk = EndpointPolicy.constantTimeEquals(
          uri.queryParameters['state'] ?? '',
          sessionPkce.state,
        );

        request.response.statusCode =
            stateOk ? HttpStatus.ok : HttpStatus.badRequest;
        request.response.headers.contentType =
            ContentType('text', 'html', charset: 'utf-8');
        if (stateOk) {
          request.response.write(_callbackHtml);
        }
        await request.response.close();

        // Гарантируем, что при обмене используются именно те PKCE и
        // callback_url, для которых был поднят этот сервер.
        _pendingPkce = sessionPkce;
        _pendingRedirectUri = sessionRedirectUri;

        await handleCallbackUri(absolute);
        break;
      }
    } catch (_) {
      // Сервер закрыт либо соединение оборвано — не критично.
    } finally {
      if (_loopbackServer == server) {
        await _stopLoopbackServer();
      } else {
        try {
          await server.close(force: true);
        } catch (_) {}
      }
    }
  }

  static const String _callbackHtml = '''
<!DOCTYPE html>
<html lang="ru">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>GenTech Chat — Polza AI</title>
  <style>
    body { background:#1B1A19; color:#F5F2EB; font-family:system-ui,sans-serif;
           display:flex; align-items:center; justify-content:center;
           height:100vh; margin:0; text-align:center; }
    .card { background:#262422; padding:32px; border-radius:24px;
            border:1px solid #3D3935; max-width:380px; }
    h2 { color:#D99A6C; margin-top:0; }
    p { color:#A8A096; line-height:1.5; }
  </style>
</head>
<body>
  <div class="card">
    <h2>Вход выполнен!</h2>
    <p>Аккаунт Polza AI подключён к GenTech Chat. Можно закрыть вкладку
       и вернуться в приложение.</p>
  </div>
</body>
</html>
''';

  /// Обрабатывает редирект от провайдера.
  ///
  /// L49-A: callback принимается ровно один раз и только при живой
  /// PKCE-сессии: точный redirect_uri (схема/хост/порт/путь),
  /// обязательный непустой state, совпадающий с сессией. Пустой,
  /// отсутствующий или неверный state, чужой callback и повторный
  /// callback отклоняются; сессия при этом расходуется, повторный
  /// вход — только новый PKCE-flow (S256).
  Future<bool> handleCallbackUri(Uri uri) async {
    if (_isExchanging) return false;

    final pkce = _pendingPkce;
    final redirectUri = _pendingRedirectUri;
    if (pkce == null || redirectUri == null || redirectUri.isEmpty) {
      // Нет активной сессии входа: callback (в т.ч. повторный) не
      // принимается и существующую авторизацию не трогает.
      return false;
    }

    // Одноразовость: сессия расходуется до любой асинхронной работы.
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _timeoutTimer?.cancel();

    final params = uri.queryParameters;
    final stateOk = EndpointPolicy.constantTimeEquals(
      params['state'] ?? '',
      pkce.state,
    );
    if (!EndpointPolicy.isExactCallback(uri, redirectUri) || !stateOk) {
      final f = FriendlyError.local(
        'Ошибка безопасности OAuth (неверный callback или state). '
            'Запустите вход заново.',
        kind: FriendlyErrorKind.auth,
        retryable: false,
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    if (params.containsKey('error')) {
      final desc = params['error_description'] ?? params['error'] ?? 'Отказ';
      final f = FriendlyError.fromProviderMessage(
        desc.toString(),
        prefix: 'Авторизация отклонена',
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    // Провайдер мог вернуть готовый ключ прямо в callback — только
    // после точной проверки callback и state выше.
    final directKey = params['key'] ?? params['api_key'];
    if (directKey != null && directKey.trim().startsWith('pza_')) {
      return _finalizeLogin(accessToken: directKey.trim());
    }

    final code = params['code']?.trim() ?? '';
    if (code.isEmpty) {
      final f = FriendlyError.local(
        'В ответе провайдера отсутствует код авторизации.',
        kind: FriendlyErrorKind.badRequest,
        retryable: true,
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    return _exchangeCodeForToken(
      code,
      pkce: pkce,
      callbackUrl: redirectUri,
    );
  }

  /// Обмен authorization_code + code_verifier (PKCE) на ключ Polza.
  ///
  /// L10-friendly-errors: одноразовый код обменивается РОВНО ОДИН раз.
  /// Автоматический повтор того же кода (form-urlencoded fallback) удалён:
  /// повтор входа — только новый PKCE-flow.
  Future<bool> _exchangeCodeForToken(
    String code, {
    required PkcePair pkce,
    required String callbackUrl,
  }) async {
    if (_isExchanging) return false;
    _isExchanging = true;

    final codeVerifier = pkce.codeVerifier;

    debugPrint(
      '[PolzaAuth] Exchanging code. callback_url: $callbackUrl, '
      'code_verifier length: ${codeVerifier.length}',
    );

    if (callbackUrl.isEmpty || codeVerifier.isEmpty) {
      _isExchanging = false;
      final f = FriendlyError.local(
        'PKCE-сессия истекла. Запустите вход заново.',
        kind: FriendlyErrorKind.auth,
        diagnostic: 'pkce session expired before token exchange',
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    final payload = <String, dynamic>{
      'grant_type': 'authorization_code',
      'code': code,
      'code_verifier': codeVerifier,
      'callback_url': callbackUrl,
    };

    try {
      final response = await _dio.post<String>(
        polzaTokenEndpoint,
        data: jsonEncode(payload),
        options: Options(
          followRedirects: false,
          headers: const <String, String>{
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );

      final body = response.data ?? '';
      final status = response.statusCode ?? 0;
      debugPrint('[PolzaAuth] /auth/token -> HTTP $status');

      if (status >= 200 && status < 300) {
        Map<String, dynamic> data = <String, dynamic>{};
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map) {
            data = Map<String, dynamic>.from(decoded);
            if (data['data'] is Map) {
              data = Map<String, dynamic>.from(data['data'] as Map);
            }
          }
        } catch (_) {}

        final key = (data['key'] ??
                data['api_key'] ??
                data['access_token'] ??
                '')
            .toString()
            .trim();
        final userId = (data['user_id'] ?? data['id'] ?? '').toString().trim();

        if (key.startsWith('pza_')) {
          await _saveDebug(raw: body, parsed: key, error: '');
          _isExchanging = false;
          return _finalizeLogin(accessToken: key, userId: userId);
        }

        await _saveDebug(
          raw: body,
          parsed: '',
          error: 'HTTP $status: no access key',
        );
        _isExchanging = false;
        final f = FriendlyError.local(
          'Сервер Polza вернул ответ без ключа доступа. '
              'Запустите вход заново.',
          kind: FriendlyErrorKind.badRequest,
          diagnostic: 'token endpoint HTTP $status without pza_ key',
        );
        cancelAuthFlow(error: f.userMessage, friendly: f);
        return false;
      }

      final f = FriendlyError.fromStatus(
        status,
        body,
        context: 'polza oauth token exchange',
      );
      await _saveDebug(
        raw: f.diagnostic,
        parsed: '',
        error: f.code,
      );
      _isExchanging = false;
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    } catch (e) {
      _isExchanging = false;
      final f = FriendlyError.fromException(
        e,
        context: 'polza oauth token exchange',
      );
      await _saveDebug(raw: f.diagnostic, parsed: '', error: f.code);
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }
  }

  /// Запись OAuth-отладки в хранилище (её читает PolzaAuthSection).
  /// L10-friendly-errors: секреты (ключи, коды, токены) сюда не пишутся.
  Future<void> _saveDebug({
    required String raw,
    required String parsed,
    required String error,
  }) async {
    try {
      await storage.setString(
        debugRawKey,
        FriendlyError.sanitizeForDiagnostic(raw),
      );
      await storage.setString(
        debugParsedKey,
        parsed.trim().isEmpty ? '' : FriendlyError.maskSecret(parsed),
      );
      await storage.setString(
        debugErrorKey,
        FriendlyError.sanitizeForDiagnostic(error),
      );
    } catch (_) {}
  }

  /// Ручное завершение входа: ссылка редиректа, код либо ключ.
  Future<bool> completeWithCodeOrKey(String rawInput) async {
    final input = rawInput.trim();
    if (input.isEmpty) return false;
    _errorMessage = null;
    _lastError = null;
    _status = PolzaAuthStatus.authenticating;
    notifyListeners();

    if (input.startsWith('http://') ||
        input.startsWith('https://') ||
        input.startsWith('gentech://')) {
      final uri = Uri.tryParse(input);
      if (uri != null) {
        // L49-A: redirect_uri НЕ выводится из вставленной ссылки:
        // callback обязан точно совпасть с активной PKCE-сессией.
        return handleCallbackUri(uri);
      }
    }
    if (!input.startsWith('pza_') && _pendingPkce != null) {
      // Ручной код: та же одноразовая PKCE-сессия, расходуется до обмена.
      final pkce = _pendingPkce!;
      final callbackUrl = _pendingRedirectUri ?? '';
      _pendingPkce = null;
      _pendingRedirectUri = null;
      _timeoutTimer?.cancel();
      return _exchangeCodeForToken(
        input,
        pkce: pkce,
        callbackUrl: callbackUrl,
      );
    }
    if (!input.startsWith('pza_')) {
      final f = FriendlyError.local(
        'Ключ Polza должен начинаться с pza_.',
        kind: FriendlyErrorKind.auth,
        retryable: false,
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }
    return _finalizeLogin(accessToken: input);
  }

  /// Финал входа: сохранение ключа, статус authenticated, уведомление
  /// слушателей и применение к настройкам.
  Future<bool> _finalizeLogin({
    required String accessToken,
    String userId = '',
  }) async {
    _timeoutTimer?.cancel();
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    await _stopLoopbackServer();

    // L10-oauth-account-metrics: новый вход — новый аккаунт. Старые
    // метрики не переносим, старые запросы обновления инвалидируем.
    _accountVersion++;
    _loadingBalance = false;

    _accessToken = accessToken;
    _status = PolzaAuthStatus.authenticated;
    _errorMessage = null;
    _lastError = null;

    _account = PolzaAccountInfo(
      userId: userId,
      email: '',
      label: 'Polza AI Аккаунт',
      balance: null,
      currency: 'RUB',
      creditLimit: null,
      limitRemaining: null,
      usedCredits: null,
      rateLimitRpm: null,
      updatedAt: DateTime.now(),
    );

    await _tokenStore.saveTokens(accessToken: accessToken);
    await _tokenStore.saveAccount(_account!);
    applyToSettings();
    await _updateActivePreset(accessToken);
    notifyListeners();
    unawaited(refreshAccountStatus());
    _syncCatalog(accessToken);
    return true;
  }

  /// Обновляет активный пресет свежим OAuth-токеном Polza AI.
  Future<void> _updateActivePreset(String token) async {
    try {
      final pr = presets.active;
      if (pr == null) return;
      if (!EndpointPolicy.isPolzaUrl(pr.baseUrl)) return;
      pr.apiKey = token;
      pr.baseUrl = polzaBaseUrl;
      await presets.upsert(pr);
    } catch (_) {}
  }

  /// Прописывает URL, ключ Polza AI и модель в активные настройки.
  void applyToSettings() {
    final token = _accessToken;
    if (token == null || token.isEmpty) return;
    final currentModel = settings.model.trim();
    settings.setConnection(
      url: polzaBaseUrl,
      key: token,
      mdl: currentModel.isEmpty ? defaultModel : currentModel,
    );
  }

  /// Запрашивает актуальный баланс, лимиты ключа и профиль аккаунта Polza
  /// через три документированных эндпоинта:
  /// 1) GET https://polza.ai/api/v2/balance   — баланс (available/amount);
  /// 2) GET https://polza.ai/api/v1/key       — лимит, расход и маска ключа;
  /// 3) GET https://polza.ai/api/auth/userinfo — id/name/email пользователя.
  /// Неудача любого эндпоинта не роняет остальные (каждый в try/catch).
  ///
  /// L10-oauth-account-metrics: отсутствие данных не считается нулём и не
  /// трактуется как «без ограничений» — соответствующие поля остаются
  /// null, а UI показывает «Недоступно». Баланс/лимит не переносятся из
  /// предыдущего ответа и не сохраняются как вечная истина.
  ///
  /// A6-oauth-live-refresh: метод ВСЕГДА идёт в сеть (никакого
  /// TTL-кэша внутри), флаг загрузки выставляется с notifyListeners()
  /// в начале и гарантированно снимается в finally; повторный вызов,
  /// пока предыдущий не завершился, подавляется — ответ всё равно будет
  /// от того же сетевого запроса.
  Future<void> refreshAccountStatus() async {
    final token = _accessToken;
    if (token == null || token.isEmpty) return;
    if (_loadingBalance) return;

    final version = _accountVersion;
    _loadingBalance = true;
    notifyListeners();

    try {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
      };

      double? balance;
      String currency = 'RUB';
      double? creditLimit;
      double? limitRemaining;
      double? usedCredits;
      var email = _account?.email ?? '';
      var label = _account?.label ?? 'Polza AI Аккаунт';
      var userId = _account?.userId ?? '';

      // --- 1) Баланс организации: GET /api/v2/balance ---
      try {
        final res = await _dio.get<dynamic>(
          polzaBalanceV2Endpoint,
          options: Options(
          followRedirects: false,
            headers: headers,
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        if (_isStale(token, version)) return;
        if (res.statusCode == 200 && res.data is Map) {
          final map = Map<String, dynamic>.from(res.data as Map);
          final root = map['data'] is Map
              ? Map<String, dynamic>.from(map['data'] as Map)
              : map;

          // Приоритет — `available` («сколько можно потратить»), фоллбэк —
          // полный кошелёк `amount`. Суммы приходят строками "1200.06000000".
          balance = _extractDouble(root, const <String>['available', 'amount']);
          final cur = (root['currency'] ?? '').toString().trim();
          if (cur.isNotEmpty) currency = cur;
        }
      } catch (_) {
        // Баланс недоступен — поле остаётся null, продолжаем.
      }
      if (_isStale(token, version)) return;

      // --- 2) Лимит и расход ключа: GET /api/v1/key (без обёртки data) ---
      try {
        final res = await _dio.get<dynamic>(
          polzaKeyEndpoint,
          options: Options(
          followRedirects: false,
            headers: headers,
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        if (_isStale(token, version)) return;
        if (res.statusCode == 200 && res.data is Map) {
          final map = Map<String, dynamic>.from(res.data as Map);
          final root = map['data'] is Map
              ? Map<String, dynamic>.from(map['data'] as Map)
              : map;

          final limit = _extractDouble(root, const <String>['limit']);
          final remaining =
              _extractDouble(root, const <String>['limit_remaining']);
          final usage = _extractDouble(root, const <String>['usage']);

          // Документация: limit == null — лимит не задан. Не заменяем
          // отсутствие лимита на «0» или «без ограничений».
          if (limit != null) {
            creditLimit = limit;
            if (remaining != null) {
              limitRemaining = remaining;
              usedCredits =
                  (limit - remaining).clamp(0.0, double.infinity).toDouble();
            } else if (usage != null) {
              usedCredits = usage;
            }
          }

          if (userId.isEmpty) {
            final cuid = (root['creator_user_id'] ?? '').toString().trim();
            if (cuid.isNotEmpty) userId = cuid;
          }
          // Поле `label` в /v1/key — маскированный ключ. Дополнительную
          // копию ключа не сохраняем и не показываем.
        }
      } catch (_) {
        // Данные ключа недоступны — лимит остаётся null.
      }
      if (_isStale(token, version)) return;

      // --- 3) Профиль пользователя: GET /api/auth/userinfo ---
      try {
        final res = await _dio.get<dynamic>(
          polzaUserinfoEndpoint,
          options: Options(
          followRedirects: false,
            headers: headers,
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        if (_isStale(token, version)) return;
        if (res.statusCode == 200 && res.data is Map) {
          final map = Map<String, dynamic>.from(res.data as Map);
          final root = map['data'] is Map
              ? Map<String, dynamic>.from(map['data'] as Map)
              : map;

          final id = (root['id'] ?? '').toString().trim();
          if (id.isNotEmpty) {
            if (userId.isEmpty) userId = id;
          }
          final emailRaw = (root['email'] ?? '').toString().trim();
          if (emailRaw.isNotEmpty) email = emailRaw;
          final nameRaw = (root['name'] ?? '').toString().trim();
          if (nameRaw.isNotEmpty) label = nameRaw;
        }
      } catch (_) {
        // Профиль недоступен (scopes не выданы / сеть) — не критично.
      }

      if (_isStale(token, version)) return;

      final updated = PolzaAccountInfo(
        userId: userId,
        email: email,
        label: label,
        // L10-oauth-account-metrics: только значения текущего ответа.
        balance: balance,
        currency: currency,
        creditLimit: creditLimit,
        limitRemaining: limitRemaining,
        usedCredits: usedCredits,
        rateLimitRpm: null,
        updatedAt: DateTime.now(),
      );
      _account = updated;
      try {
        await _tokenStore.saveAccount(updated);
      } catch (_) {}
    } finally {
      if (_accountVersion == version) {
        _loadingBalance = false;
        notifyListeners();
      }
    }
  }

  bool _isStale(String token, int version) =>
      _accessToken != token || _accountVersion != version;

  static double? _extractDouble(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = PolzaAccountInfo._toDouble(map[k]);
      if (v != null) return v;
    }
    return null;
  }

  /// A2-2: тестовая установка сессии БЕЗ сетевых побочных эффектов
  /// (applyToSettings / _syncCatalog / refreshAccountStatus не вызываются).
  /// Используется живыми тестами A2-2 (ключ в запросе == ключ сессии).
  @visibleForTesting
  void debugAuthenticatedSession(String token) {
    _accountVersion++;
    _loadingBalance = false;
    _accessToken = token;
    _account = null;
    _status = PolzaAuthStatus.authenticated;
    _errorMessage = null;
    _lastError = null;
    notifyListeners();
  }

  /// A2-2: сброс сессии для изоляции тестов (без сетевых побочных эффектов).
  @visibleForTesting
  void debugResetSession() {
    _accountVersion++;
    _loadingBalance = false;
    _accessToken = null;
    _account = null;
    _errorMessage = null;
    _lastError = null;
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    _status = PolzaAuthStatus.unauthenticated;
    notifyListeners();
  }

  /// L10-friendly-errors: тестовые helper'ы для проверки нового flow.
  @visibleForTesting
  void debugSeedPendingPkceForTest(PkcePair pkce, String redirectUri) {
    _pendingPkce = pkce;
    _pendingRedirectUri = redirectUri;
    _isExchanging = false;
  }

  @visibleForTesting
  PkcePair? get debugPendingPkceForTest => _pendingPkce;

  @visibleForTesting
  String? get debugPendingRedirectUriForTest => _pendingRedirectUri;

  /// Отмена текущего ожидания авторизации.
  void cancelAuthFlow({String? error, FriendlyError? friendly}) {
    _timeoutTimer?.cancel();
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    unawaited(_stopLoopbackServer());
    if (friendly != null) {
      _lastError = friendly;
      _errorMessage = friendly.userMessage;
    } else if (error != null) {
      final safe = FriendlyError.sanitizeProviderReason(error);
      final f = FriendlyError.local(
        safe.isEmpty
            ? 'Не удалось выполнить действие. Повторите попытку.'
            : safe,
        kind: FriendlyErrorKind.unknown,
        diagnostic: error,
      );
      _lastError = f;
      _errorMessage = f.userMessage;
    } else {
      _lastError = null;
      _errorMessage = null;
    }
    _status = _errorMessage != null
        ? PolzaAuthStatus.error
        : (_accessToken != null && _accessToken!.isNotEmpty
            ? PolzaAuthStatus.authenticated
            : PolzaAuthStatus.unauthenticated);
    notifyListeners();
  }

  /// Выход из аккаунта Polza AI с очисткой хранилища.
  Future<void> logout() async {
    _timeoutTimer?.cancel();
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    await _stopLoopbackServer();

    // L10-oauth-account-metrics: смена аккаунта — инвалидируем запросы
    // старого аккаунта и очищаем все сохранённые метрики/профиль.
    _accountVersion++;
    _loadingBalance = false;

    final oldToken = _accessToken;
    _accessToken = null;
    _account = null;
    _errorMessage = null;
    _lastError = null;
    _status = PolzaAuthStatus.unauthenticated;
    await _tokenStore.clear();
    try {
      await storage.setString(debugParsedKey, '');
    } catch (_) {}

    if (oldToken != null &&
        oldToken.isNotEmpty &&
        settings.apiKey.trim() == oldToken.trim()) {
      settings.setConnection(key: '');
    }
    notifyListeners();
  }

  Future<void> _stopLoopbackServer() async {
    final s = _loopbackServer;
    _loopbackServer = null;
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
    }
  }
}
