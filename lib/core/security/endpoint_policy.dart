// Copyright (c) 2026 Minkail. All rights reserved.

/// L49-A: точная адресация подключений и ключей.
///
/// Провайдер определяется ТОЛЬКО разобранным URI и границей домена
/// (host == domain либо host оканчивается на ".domain"), никогда
/// подстрокой: `evilpolza.ai`, `polza.ai.evil.example` и
/// `https://polza.ai@evil.example/` — не Polza. Ключ подключения
/// разрешается отправлять только на тот же origin (scheme + host +
/// эффективный порт), для которого он настроен; для известных
/// сервисов дополнительно требуется их точный домен.
abstract final class EndpointPolicy {
  static const String polzaDomain = 'polza.ai';
  static const String routerAiDomain = 'routerai.ru';
  static const String openRouterDomain = 'openrouter.ai';

  /// Единственный хост Gemini Live API. Отдельного Google-подключения
  /// в приложении нет: ключом Live может быть только ключ подключения,
  /// чей baseUrl указывает ровно на этот хост.
  static const String googleLiveHost = 'generativelanguage.googleapis.com';

  /// Разбирает абсолютный http(s)/ws(s) URL без учётных данных.
  /// null — адрес непригоден для авторизованного запроса.
  static Uri? parseEndpoint(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final uri = Uri.tryParse(s);
    if (uri == null) return null;
    const schemes = <String>{'http', 'https', 'ws', 'wss'};
    if (!schemes.contains(uri.scheme.toLowerCase())) return null;
    if (!uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.userInfo.isNotEmpty) return null;
    return uri;
  }

  static String hostOf(String raw) =>
      parseEndpoint(raw)?.host.toLowerCase() ?? '';

  /// Граница домена: сам домен или его поддомен, не подстрока.
  static bool hostMatchesDomain(String host, String domain) {
    final h = host.trim().toLowerCase();
    final d = domain.trim().toLowerCase();
    if (h.isEmpty || d.isEmpty) return false;
    return h == d || h.endsWith('.$d');
  }

  static bool isPolzaUrl(String raw) =>
      hostMatchesDomain(hostOf(raw), polzaDomain);

  static bool isRouterAiUrl(String raw) =>
      hostMatchesDomain(hostOf(raw), routerAiDomain);

  static bool isOpenRouterUrl(String raw) =>
      hostMatchesDomain(hostOf(raw), openRouterDomain);

  static bool isGoogleLiveUrl(String raw) => hostOf(raw) == googleLiveHost;

  /// Имя известного сервиса по точному домену: 'Polza AI', 'RouterAI',
  /// 'Google', '' — адрес не задан/непригоден, 'custom' — сторонний.
  static String serviceOf(String raw) {
    final uri = parseEndpoint(raw);
    if (uri == null) return raw.trim().isEmpty ? '' : 'custom';
    final host = uri.host.toLowerCase();
    if (hostMatchesDomain(host, routerAiDomain)) return 'RouterAI';
    if (hostMatchesDomain(host, polzaDomain)) return 'Polza AI';
    if (host == googleLiveHost) return 'Google';
    return 'custom';
  }

  static int _effectivePort(Uri uri) {
    if (uri.hasPort) return uri.port;
    return switch (uri.scheme.toLowerCase()) {
      'https' || 'wss' => 443,
      _ => 80,
    };
  }

  /// Один и тот же origin: схема, хост и эффективный порт совпадают.
  static bool sameOrigin(String a, String b) {
    final ua = parseEndpoint(a);
    final ub = parseEndpoint(b);
    if (ua == null || ub == null) return false;
    return ua.scheme.toLowerCase() == ub.scheme.toLowerCase() &&
        ua.host.toLowerCase() == ub.host.toLowerCase() &&
        _effectivePort(ua) == _effectivePort(ub);
  }

  /// Можно ли отправить ключ, настроенный для [keyOwnerBaseUrl],
  /// на [requestUrl]. Требуются: пригодные адреса, один origin и —
  /// если владелец относится к известному сервису — тот же точный
  /// домен у адреса запроса (origin это уже гарантирует, проверка
  /// оставлена явной для читаемости аудита).
  static bool keyMayGoTo({
    required String keyOwnerBaseUrl,
    required String requestUrl,
  }) {
    if (!sameOrigin(keyOwnerBaseUrl, requestUrl)) return false;
    final owner = serviceOf(keyOwnerBaseUrl);
    if (owner == 'custom' || owner.isEmpty) return true;
    return serviceOf(requestUrl) == owner;
  }

  /// Собирает URL запроса из baseUrl и пути и проверяет, что итог
  /// остался на том же origin. null — запрос запрещён.
  static Uri? authorizedUri(String baseUrl, String path) {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (parseEndpoint(base) == null) return null;
    final suffix = path.startsWith('/') ? path : '/$path';
    final uri = Uri.tryParse('$base$suffix');
    if (uri == null || uri.userInfo.isNotEmpty) return null;
    if (!sameOrigin(base, uri.toString())) return null;
    return uri;
  }

  /// Точный OAuth callback: схема, хост, порт и путь совпадают с
  /// зарегистрированным redirect_uri; фрагмент запрещён. Query —
  /// носитель code/state, он проверяется отдельно.
  static bool isExactCallback(Uri incoming, String expectedRedirectUri) {
    final expected = Uri.tryParse(expectedRedirectUri.trim());
    if (expected == null) return false;
    if (incoming.hasFragment) return false;
    if (incoming.userInfo.isNotEmpty) return false;
    return incoming.scheme.toLowerCase() == expected.scheme.toLowerCase() &&
        incoming.host.toLowerCase() == expected.host.toLowerCase() &&
        _effectivePort(incoming) == _effectivePort(expected) &&
        incoming.path == expected.path;
  }

  /// Сравнение state без раннего выхода по первому различию.
  static bool constantTimeEquals(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    var diff = a.length ^ b.length;
    final n = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      final ca = i < a.length ? a.codeUnitAt(i) : 0;
      final cb = i < b.length ? b.codeUnitAt(i) : 0;
      diff |= ca ^ cb;
    }
    return diff == 0;
  }

  /// Имя заголовка несёт секрет (ключ/токен/cookie/пароль).
  static bool isSecretHeaderName(String name) {
    final n = name.trim().toLowerCase();
    if (n.isEmpty) return false;
    const exact = <String>{
      'authorization',
      'proxy-authorization',
      'cookie',
      'x-api-key',
      'api-key',
      'x-auth-token',
      'x-access-token',
    };
    if (exact.contains(n)) return true;
    return n.contains('api-key') ||
        n.contains('apikey') ||
        n.contains('token') ||
        n.contains('secret') ||
        n.contains('password') ||
        n.contains('auth');
  }

  /// Подключение модели-инструмента / поисковой модели.
  ///
  /// Правила изоляции:
  ///  * у инструмента задан свой baseUrl — ключ только его собственный
  ///    (apiKey/заголовок), а ключ основного подключения допустим лишь
  ///    при совпадении origin с основным;
  ///  * baseUrl инструмента пуст — работает пара основного подключения
  ///    целиком, ключ инструмента на чужой адрес не отправляется.
  /// Возвращает (baseUrl, apiKey); пустой ключ — честная ошибка
  /// вызывающего, а не подмена чужим ключом.
  static ({String baseUrl, String apiKey}) resolveToolConnection({
    required String toolBaseUrl,
    required String toolApiKey,
    required String mainBaseUrl,
    required String mainApiKey,
  }) {
    final toolBase = toolBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final toolKey = _cleanKey(toolApiKey);
    final mainBase = mainBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final mainKey = _cleanKey(mainApiKey);
    if (toolBase.isEmpty) {
      return (baseUrl: mainBase, apiKey: mainKey);
    }
    if (toolKey.isNotEmpty) {
      return (baseUrl: toolBase, apiKey: toolKey);
    }
    if (mainKey.isNotEmpty &&
        keyMayGoTo(keyOwnerBaseUrl: mainBase, requestUrl: toolBase)) {
      return (baseUrl: toolBase, apiKey: mainKey);
    }
    return (baseUrl: toolBase, apiKey: '');
  }

  static String _cleanKey(String raw) => raw
      .trim()
      .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '')
      .trim();
}
