// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_state.dart';
import '../catalog/provider_catalog_service.dart';
import '../errors/friendly_error.dart';
import '../storage.dart';
import 'polza_auth_service.dart' show PkcePair;

/// Глобальный экземпляр сервиса авторизации RouterAI.
final RouterAiAuthService routerAiAuth = RouterAiAuthService();

/// Состояния процесса авторизации RouterAI.
enum RouterAiAuthStatus {
  unauthenticated,
  authenticating,
  authenticated,
  error,
}

/// Минимальные сведения об аккаунте RouterAI: OAuth отдаёт только ключ,
/// профиль хранит метку и время обновления.
///
/// L10-oauth-account-metrics: баланс/лимит RouterAI в REST-документации
/// не документированы для OAuth-ключа, поэтому как вечная истина они
/// здесь не хранятся; UI показывает «Недоступно».
class RouterAiAccountInfo {
  final String userId;
  final String label;
  final DateTime updatedAt;

  const RouterAiAccountInfo({
    this.userId = '',
    this.label = 'RouterAI Аккаунт',
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'userId': userId,
        'label': label,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory RouterAiAccountInfo.fromJson(Map<String, dynamic> json) {
    return RouterAiAccountInfo(
      userId: (json['userId'] ?? '').toString(),
      label: (json['label'] ?? 'RouterAI Аккаунт').toString(),
      updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Хранилище OAuth-ключа RouterAI (ключ формата sk-...).
///
/// R-AUTH-1-switch: хранение ключей раздельное и остаётся раздельным —
/// ключ RouterAI живёт под 'routerai_secure_access_token_v1', ключ Polza
/// под 'polza_secure_access_token_v1' (SecureTokenStore Polza-сервиса),
/// ручной ключ — 'apiKey'. Ничего не смешивается и не переезжает.
class RouterAiTokenStore {
  static const String _kAccessKey = 'routerai_secure_access_token_v1';
  static const String _kAccountKey = 'routerai_account_info_v1';

  Future<void> saveTokens({required String accessToken}) =>
      storage.setString(_kAccessKey, accessToken);

  /// Ключ валиден только в форме sk-...: прочее содержимое стирается.
  Future<String?> readAccessToken() async {
    final raw = await storage.getString(_kAccessKey);
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith('sk-')) {
      await storage.setString(_kAccessKey, '');
      return null;
    }
    return raw;
  }

  Future<void> saveAccount(RouterAiAccountInfo info) =>
      storage.setString(_kAccountKey, jsonEncode(info.toJson()));

  Future<RouterAiAccountInfo?> readAccount() async {
    final raw = await storage.getString(_kAccountKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return RouterAiAccountInfo.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() async {
    await storage.setString(_kAccessKey, '');
    await storage.setString(_kAccountKey, '');
  }
}

/// Сервис авторизации через RouterAI по OAuth 2.0 PKCE.
///
/// Архитектура повторяет PolzaAuthService: локальный loopback-сервер
/// перехватывает редирект браузера, PKCE-пара ([PkcePair]) защищает обмен
/// кода, сессии входа изолированы друг от друга. Отличия по документации
/// RouterAI: авторизация на /auth, обмен — POST /api/v1/auth/keys с телом
/// {"code", "code_verifier", "callback_url"} (БЕЗ grant_type), в ответе —
/// {"key": "sk-..."}.
class RouterAiAuthService extends ChangeNotifier {
  static const String routeraiBaseUrl = 'https://routerai.ru/api/v1';
  static const String routeraiAuthEndpoint = 'https://routerai.ru/auth';
  static const String routeraiTokenEndpoint =
      'https://routerai.ru/api/v1/auth/keys';
  static const String defaultModel = 'deepseek/deepseek-chat';

  /// Имя приложения, которое RouterAI ожидает в параметре app_name.
  static const String appName = 'GenTech Chat';

  /// Ключи OAuth-отладки; их читает RouterAiAuthSection.
  static const String debugRawKey = 'routerai_oauth_debug_raw';
  static const String debugParsedKey = 'routerai_oauth_debug_parsed';
  static const String debugErrorKey = 'routerai_oauth_debug_error';

  final RouterAiTokenStore _tokenStore = RouterAiTokenStore();
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  RouterAiAuthStatus _status = RouterAiAuthStatus.unauthenticated;
  String? _accessToken;
  RouterAiAccountInfo? _account;
  String? _errorMessage;
  FriendlyError? _lastError;
  bool _loadingBalance = false;

  /// L10-oauth-account-metrics: версия аккаунта для инвалидации
  /// устаревших ответов при смене сессии/выходе.
  int _accountVersion = 0;

  PkcePair? _pendingPkce;
  String? _pendingRedirectUri;
  HttpServer? _loopbackServer;
  Timer? _timeoutTimer;
  bool _isExchanging = false;

  RouterAiAuthStatus get status => _status;

  String get accessToken => _accessToken ?? '';

  bool get isAuthenticated =>
      _status == RouterAiAuthStatus.authenticated &&
      (_accessToken != null && _accessToken!.isNotEmpty);
  bool get isAuthenticating => _status == RouterAiAuthStatus.authenticating;

  /// A6-oauth-live-refresh: флаг обновления данных аккаунта — по аналогии
  /// с PolzaAuthService.isLoadingBalance, его читает RouterAiAuthSection
  /// для показа спиннера вместо значка обновления.
  bool get isLoadingBalance => _loadingBalance;
  RouterAiAccountInfo? get account => _account;
  String? get errorMessage => _errorMessage;

  /// L10-friendly-errors: безопасная и диагностическая части ошибки.
  FriendlyError? get lastError => _lastError;
  String? get errorDiagnostic => _lastError?.diagnostic;
  bool get canRetryError => _lastError?.retryable ?? false;

  /// Маскированное представление ключа (служебно; в UI L10 ключ не
  /// выводится).
  String get maskedToken {
    final t = _accessToken ?? '';
    if (t.isEmpty) return '';
    if (t.length <= 10) return '••••••••';
    return '${t.substring(0, 7)}••••${t.substring(t.length - 4)}';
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
    _accountVersion++;
    _loadingBalance = false;
    try {
      final token = await _tokenStore.readAccessToken();
      final cached = await _tokenStore.readAccount();
      _accessToken = token;

      if (token == null || token.isEmpty) {
        _account = null;
        _status = RouterAiAuthStatus.unauthenticated;
        await _tokenStore.clear();
        notifyListeners();
        return;
      }

      _account = cached;
      _status = RouterAiAuthStatus.authenticated;
      if (settings.apiKey.trim().isEmpty) applyToSettings();
      notifyListeners();
      _syncCatalog(token);
    } catch (_) {
      _status = RouterAiAuthStatus.unauthenticated;
    }
  }

  /// Автозагрузка каталога моделей RouterAI (providerCatalog.sync):
  /// вызывается при восстановлении сессии на старте приложения и после
  /// успешного OAuth-входа. Ошибки сети игнорируются.
  void _syncCatalog(String token) {
    try {
      unawaited(providerCatalog.sync(
        CatalogConnection(
          id: 'routerai',
          baseUrl: routeraiBaseUrl,
          apiKey: token,
        ),
        force: true,
      ));
    } catch (_) {}
  }

  /// Запуск входа: поднимаем loopback-сервер и открываем страницу
  /// авторизации RouterAI в системном браузере.
  Future<void> startOAuthPkceFlow() async {
    if (_accessToken != null && _accessToken!.isNotEmpty) {
      _status = RouterAiAuthStatus.authenticated;
      _errorMessage = null;
      _lastError = null;
      notifyListeners();
      return;
    }

    await _stopLoopbackServer();
    _isExchanging = false;
    _errorMessage = null;
    _lastError = null;
    _status = RouterAiAuthStatus.authenticating;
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
    final redirectUri =
        'http://127.0.0.1:${server.port}/auth/routerai/callback';
    _pendingRedirectUri = redirectUri;

    // PKCE и callback_url передаются в слушатель локально: исключает
    // рассинхрон между сессиями входа.
    unawaited(_listenLoopback(server, pkce, redirectUri));

    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(minutes: 5), () {
      if (_status == RouterAiAuthStatus.authenticating) {
        final f = FriendlyError.local(
          'Время ожидания входа в браузере истекло. Попробуйте снова.',
          kind: FriendlyErrorKind.timeout,
          diagnostic: 'oauth waiting timeout',
        );
        cancelAuthFlow(error: f.userMessage, friendly: f);
      }
    });

    // Параметры авторизации — ровно по документации RouterAI.
    final authUri = Uri.parse(routeraiAuthEndpoint).replace(
      queryParameters: <String, String>{
        'callback_url': redirectUri,
        'code_challenge': pkce.codeChallenge,
        'code_challenge_method': 'S256',
        'state': pkce.state,
        'app_name': appName,
      },
    );

    // L10-friendly-errors: в лог не попадают state/code_challenge/code.
    debugPrint('[RouterAiAuth] Opening authorize URL: '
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
    try {
      await for (final HttpRequest request in server) {
        final uri = request.uri;

        // Игнорируем запросы иконок и preflight-запросы браузера.
        if (request.method == 'OPTIONS' || uri.path.contains('favicon')) {
          request.response.statusCode = HttpStatus.noContent;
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

        // Страница успешного завершения в браузер.
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType =
            ContentType('text', 'html', charset: 'utf-8');
        request.response.write(_callbackHtml);
        await request.response.close();

        // Гарантируем, что при обмене используются именно те PKCE и
        // callback_url, для которых был поднят этот сервер.
        _pendingPkce = sessionPkce;
        _pendingRedirectUri = sessionRedirectUri;

        await handleCallbackUri(uri);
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
  <title>GenTech Chat — RouterAI</title>
  <style>
    body { background:#1B1A19; color:#F5F2EB; font-family:system-ui,sans-serif;
           display:flex; align-items:center; justify-content:center;
           height:vh; margin:0; text-align:center; }
    .card { background:#262422; padding:32px; border-radius:24px;
            border:1px solid #3D3935; max-width:380px; }
    h2 { color:#D99A6C; margin-top:0; }
    p { color:#A8A096; line-height:1.5; }
  </style>
</head>
<body>
  <div class="card">
    <h2>Вход выполнен!</h2>
    <p>Аккаунт RouterAI подключён к GenTech Chat. Можно закрыть вкладку
       и вернуться в приложение.</p>
  </div>
</body>
</html>
''';

  /// Обрабатывает редирект от провайдера.
  Future<bool> handleCallbackUri(Uri uri) async {
    if (_isExchanging) return false;

    final params = uri.queryParameters;
    if (params.containsKey('error')) {
      final desc = params['error_description'] ?? params['error'] ?? 'Отказ';
      final f = FriendlyError.fromProviderMessage(
        desc.toString(),
        prefix: 'Авторизация отклонена',
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    final expectedState = _pendingPkce?.state;
    final incomingState = params['state'];
    if (expectedState != null &&
        incomingState != null &&
        incomingState.isNotEmpty &&
        incomingState != expectedState) {
      final f = FriendlyError.local(
        'Ошибка безопасности OAuth (несовпадение параметра state).',
        kind: FriendlyErrorKind.auth,
        retryable: false,
      );
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }

    // Провайдер мог вернуть готовый ключ прямо в callback.
    final directKey = params['key'] ?? params['api_key'];
    if (directKey != null && directKey.trim().startsWith('sk-')) {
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

    return _exchangeCodeForToken(code);
  }

  /// Обмен authorization_code + code_verifier (PKCE) на ключ RouterAI.
  /// Тело — ровно по документации: {"code", "code_verifier",
  /// "callback_url"} без grant_type; ответ: {"key": "sk-..."}.
  ///
  /// L10-friendly-errors: одноразовый код обменивается РОВНО ОДИН раз.
  /// Автоматический повтор того же кода (form-urlencoded fallback) удалён:
  /// повтор входа — только новый PKCE-flow.
  Future<bool> _exchangeCodeForToken(String code) async {
    if (_isExchanging) return false;
    _isExchanging = true;

    final pkce = _pendingPkce;
    final callbackUrl = _pendingRedirectUri ?? '';
    final codeVerifier = pkce?.codeVerifier ?? '';

    debugPrint(
      '[RouterAiAuth] Exchanging code. callback_url: $callbackUrl, '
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
      'code': code,
      'code_verifier': codeVerifier,
      'callback_url': callbackUrl,
    };

    try {
      final response = await _dio.post<String>(
        routeraiTokenEndpoint,
        data: jsonEncode(payload),
        options: Options(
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
      debugPrint('[RouterAiAuth] /auth/keys -> HTTP $status');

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

        final key = (data['key'] ?? data['api_key'] ?? '').toString().trim();
        final userId = (data['user_id'] ?? data['id'] ?? '').toString().trim();

        if (key.startsWith('sk-')) {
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
          'Сервер RouterAI вернул ответ без ключа доступа. '
              'Запустите вход заново.',
          kind: FriendlyErrorKind.badRequest,
          diagnostic: 'token endpoint HTTP $status without sk- key',
        );
        cancelAuthFlow(error: f.userMessage, friendly: f);
        return false;
      }

      final f = FriendlyError.fromStatus(
        status,
        body,
        context: 'routerai oauth token exchange',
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
        context: 'routerai oauth token exchange',
      );
      await _saveDebug(raw: f.diagnostic, parsed: '', error: f.code);
      cancelAuthFlow(error: f.userMessage, friendly: f);
      return false;
    }
  }

  /// Запись OAuth-отладки в хранилище (её читает RouterAiAuthSection).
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
    _status = RouterAiAuthStatus.authenticating;
    notifyListeners();

    if (input.startsWith('http://') ||
        input.startsWith('https://') ||
        input.startsWith('gentech://')) {
      final uri = Uri.tryParse(input);
      if (uri != null) {
        // Пользователь вставил полный callback URL вручную: базовый
        // callback_url совпадает с тем, куда редиректнул сервер.
        _pendingRedirectUri ??=
            '${uri.scheme}://${uri.authority}${uri.path}';
        return handleCallbackUri(uri);
      }
    }
    if (!input.startsWith('sk-') && _pendingPkce != null) {
      return _exchangeCodeForToken(input);
    }
    if (!input.startsWith('sk-')) {
      final f = FriendlyError.local(
        'Ключ RouterAI должен начинаться с sk-.',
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

    // L10-oauth-account-metrics: новый вход — новый аккаунт; старые
    // данные и запросы обновления не переносятся.
    _accountVersion++;
    _loadingBalance = false;

    _accessToken = accessToken;
    _status = RouterAiAuthStatus.authenticated;
    _errorMessage = null;
    _lastError = null;

    _account = RouterAiAccountInfo(
      userId: userId,
      label: 'RouterAI Аккаунт',
      updatedAt: DateTime.now(),
    );

    await _tokenStore.saveTokens(accessToken: accessToken);
    await _tokenStore.saveAccount(_account!);
    applyToSettings();
    await _updateActivePreset(accessToken);
    notifyListeners();
    _syncCatalog(accessToken);
    return true;
  }

  /// Обновляет активный пресет свежим OAuth-ключом RouterAI (если пресет
  /// относится к этому провайдеру).
  Future<void> _updateActivePreset(String token) async {
    try {
      final pr = presets.active;
      if (pr == null) return;
      if (!pr.baseUrl.trim().toLowerCase().contains('routerai.ru')) return;
      pr.apiKey = token;
      pr.baseUrl = routeraiBaseUrl;
      await presets.upsert(pr);
    } catch (_) {}
  }

  /// Прописывает URL, ключ RouterAI и модель в активные настройки.
  ///
  /// R-AUTH-1-switch: settings.baseUrl — точка правды активного
  /// подключения (effectiveConfig() выбирает провайдера по ней), поэтому
  /// здесь адрес routerai.ru/api/v1 записывается всегда. Системный
  /// дефолтный пресет синхронизируется с новым подключением: его
  /// адрес и ключ обновляются, чтобы совпадать с фактическим маршрутом
  /// запросов (модель системного пресета не трогается — она уже
  /// синхронизирована в setConnection).
  void applyToSettings() {
    final token = _accessToken;
    if (token == null || token.isEmpty) return;
    final currentModel = settings.model.trim();
    settings.setConnection(
      url: routeraiBaseUrl,
      key: token,
      mdl: currentModel.isEmpty ? defaultModel : currentModel,
    );
    try {
      final pr = presets.byId(PresetStore.defaultPresetId);
      if (pr != null) {
        pr.baseUrl = routeraiBaseUrl;
        pr.apiKey = token;
        unawaited(presets.upsert(pr));
      }
    } catch (_) {}
  }

  /// A6-oauth-live-refresh + R-AUTH-1-switch: обновление данных аккаунта
  /// RouterAI при ручном нажатии и при открытии настроек.
  ///
  /// Проверку ЖИВОСТИ ключа нельзя строить на GET /api/v1/models: это
  /// публичный каталог, он отдаёт 200 без ключа. Документация RouterAI
  /// выделяет обычному ключу (sk-...) только вызовы моделей, а управление
  /// ключами (/api/v1/keys/*) доступно лишь мастер-ключу — приложению
  /// мастер-ключ не нужен и не хранится. Поэтому живость сессии
  /// подтверждается РЕАКТИВНО по HTTP 401 от реальных запросов
  /// (ChatService._round), а здесь дополнительно: если каталог всё же
  /// ответил 401/403 — токен протух (перевыпущен в личном кабинете),
  /// сессия закрывается сразу. Успешный ответ обновляет метку времени
  /// аккаунта.
  ///
  /// L10-oauth-account-metrics: в живой документации RouterAI
  /// (https://routerai.ru/llms-full.txt, guides/overview/oauth-pkce.md,
  /// guides/overview/authentication.md, guides/overview/team-management.md)
  /// нет REST-эндпоинта баланса/лимита для обычного OAuth-ключа. Баланс
  /// описан только как MCP-инструмент get_balance сервера
  /// https://routerai.ru/api/v1/mcp (guides/mcp/overview.md), а не как
  /// REST GET. Поэтому эндпоинт не выдумывается, баланс/лимит остаются
  /// «Недоступно», а каталог моделей обновляется независимо.
  ///
  /// Флаг загрузки выставляется с notifyListeners() в начале
  /// и гарантированно снимается в finally; повторный вызов, пока
  /// предыдущий не завершился, подавляется.
  Future<void> refreshAccountStatus() async {
    final token = _accessToken;
    if (token == null || token.isEmpty) return;
    if (_loadingBalance) return;

    final version = _accountVersion;
    _loadingBalance = true;
    notifyListeners();

    try {
      final res = await _dio.get<dynamic>(
        '$routeraiBaseUrl/models',
        options: Options(
          headers: <String, String>{
            'Authorization': 'Bearer $token',
            'Accept': 'application/json',
          },
          validateStatus: (s) => s != null && s < 500,
        ),
      );
      if (_accountVersion != version || _accessToken != token) return;

      final status = res.statusCode ?? 0;
      if (status == 401 || status == 403) {
        debugPrint('[RouterAiAuth] refresh: ключ не принят (HTTP $status) '
            '— закрываем сессию');
        await logout();
        return;
      }
      if (status >= 200 && status < 300) {
        final updated = RouterAiAccountInfo(
          userId: _account?.userId ?? '',
          label: _account?.label ?? 'RouterAI Аккаунт',
          updatedAt: DateTime.now(),
        );
        _account = updated;
        try {
          await _tokenStore.saveAccount(updated);
        } catch (_) {}
      }
    } catch (_) {
      // Сеть недоступна — сохраняем прежний профиль, ключ не трогаем.
    } finally {
      if (_accountVersion == version) {
        _loadingBalance = false;
        notifyListeners();
      }
    }
  }

  /// A2-2: тестовая установка сессии БЕЗ сетевых побочных эффектов
  /// (applyToSettings / _syncCatalog / _updateActivePreset не вызываются).
  /// Используется живыми тестами A2-2 (ключ в запросе == ключ сессии).
  @visibleForTesting
  void debugAuthenticatedSession(String token) {
    _accountVersion++;
    _loadingBalance = false;
    _accessToken = token;
    _account = null;
    _status = RouterAiAuthStatus.authenticated;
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
    _status = RouterAiAuthStatus.unauthenticated;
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
        ? RouterAiAuthStatus.error
        : (_accessToken != null && _accessToken!.isNotEmpty
            ? RouterAiAuthStatus.authenticated
            : RouterAiAuthStatus.unauthenticated);
    notifyListeners();
  }

  /// Выход из аккаунта RouterAI с очисткой хранилища.
  Future<void> logout() async {
    _timeoutTimer?.cancel();
    _pendingPkce = null;
    _pendingRedirectUri = null;
    _isExchanging = false;
    await _stopLoopbackServer();

    // L10-oauth-account-metrics: инвалидируем запросы старого аккаунта.
    _accountVersion++;
    _loadingBalance = false;

    final oldToken = _accessToken;
    _accessToken = null;
    _account = null;
    _errorMessage = null;
    _lastError = null;
    _status = RouterAiAuthStatus.unauthenticated;
    await _tokenStore.clear();
    try {
      await storage.setString(debugParsedKey, '');
    } catch (_) {}

    // Если в настройках лежал именно этот RouterAI-ключ — убираем его,
    // чтобы запросы не уходили с протухшим ключом.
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
