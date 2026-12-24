// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// L24-link-local-fetch: локальное чтение страницы для инструмента
/// «Выжимка по ссылке». Живой тест #954 показал: провайдерский
/// web_fetch слаб на редиректах (share.google → Forbes Life вернул
/// только страницу редиректа и служебную картинку) и защищённых
/// сайтах. Телефон скачивает страницу сам, следуя редиректам, и
/// передаёт модели извлечённый текст; провайдерский fetch остаётся
/// fallback-ом, если локально не получилось.

/// Один HTTP-ответ без следования редиректам (транспорт для тестов).
class LocalPageResponse {
  final int statusCode;
  final Map<String, List<String>> headers;
  final List<int> bodyBytes;

  /// Тело обрезано лимитом размера при скачивании.
  final bool bodyTruncated;

  const LocalPageResponse({
    required this.statusCode,
    this.headers = const <String, List<String>>{},
    this.bodyBytes = const <int>[],
    this.bodyTruncated = false,
  });

  String? header(String name) {
    final values = headers[name.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.join(', ');
  }
}

typedef LocalPageTransport = Future<LocalPageResponse> Function(
  Uri url,
  Map<String, String> headers,
  Duration timeout,
);

typedef LocalHostResolver = Future<List<InternetAddress>> Function(
  String host,
);

/// Результат локального чтения одной ссылки.
class LocalPageResult {
  final String requestedUrl;

  /// Итоговый URL после редиректов (при неудаче — последний известный).
  final String finalUrl;

  /// Извлечённый текст; пустой при неудаче.
  final String text;
  final String title;

  /// Текст обрезан лимитом символов/размера ответа.
  final bool truncated;

  /// Причина неудачи для диагностики (null при успехе).
  final String? failure;

  const LocalPageResult({
    required this.requestedUrl,
    required this.finalUrl,
    this.text = '',
    this.title = '',
    this.truncated = false,
    this.failure,
  });

  bool get ok => failure == null && text.trim().isNotEmpty;
}

/// Что уходит модели и нужен ли ещё провайдерский fetch.
class LinkSummaryLocalPlan {
  /// Дополнение к заданию модели: тексты локально прочитанных страниц
  /// (пустое, если локально ничего не прочиталось).
  final String promptSuffix;

  /// Ссылки, которые локально не прочитались: для них остаётся
  /// провайдерский web_fetch.
  final List<String> providerFetchUrls;

  const LinkSummaryLocalPlan({
    required this.promptSuffix,
    required this.providerFetchUrls,
  });

  bool get needsProviderFetch => providerFetchUrls.isNotEmpty;
}

/// Собирает план выжимки из результатов локального чтения: успешные
/// страницы уходят текстом в задание (провайдеру за них не платим),
/// неудачные остаются провайдерскому web_fetch.
LinkSummaryLocalPlan planLinkSummaryLocalFetch(
  List<LocalPageResult> results,
) {
  final blocks = <String>[];
  final failed = <String>[];
  for (final r in results) {
    if (r.ok) {
      final b = StringBuffer()
        ..writeln('--- Текст страницы, прочитанный приложением локально ---')
        ..writeln('Исходная ссылка: ${r.requestedUrl}')
        ..writeln('Итоговый URL после редиректов: ${r.finalUrl}');
      if (r.title.isNotEmpty) b.writeln('Заголовок: ${r.title}');
      if (r.truncated) {
        b.writeln(
          '(текст обрезан лимитом приложения; обозначь эту границу '
          'в выжимке)',
        );
      }
      b
        ..writeln()
        ..write(r.text);
      blocks.add(b.toString());
    } else {
      failed.add(r.requestedUrl);
    }
  }
  return LinkSummaryLocalPlan(
    promptSuffix: blocks.isEmpty ? '' : '\n\n${blocks.join('\n\n')}',
    providerFetchUrls: failed,
  );
}

class LocalPageFetcher {
  final LocalPageTransport _transport;
  final LocalHostResolver _resolver;
  final Duration totalTimeout;
  final int maxRedirects;
  final int maxTextChars;

  LocalPageFetcher({
    LocalPageTransport? transport,
    LocalHostResolver? resolver,
    this.totalTimeout = const Duration(seconds: 15),
    this.maxRedirects = 5,
    this.maxTextChars = 20000,
  })  : _transport = transport ?? _defaultTransport,
        _resolver = resolver ?? InternetAddress.lookup;

  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// Читает до [maxUrls] ссылок параллельно; порядок сохраняется.
  Future<List<LocalPageResult>> fetchAll(
    List<String> urls, {
    int maxUrls = 3,
  }) {
    return Future.wait(<Future<LocalPageResult>>[
      for (final u in urls.take(maxUrls)) fetch(u),
    ]);
  }

  Future<LocalPageResult> fetch(String rawUrl) async {
    final parsed = Uri.tryParse(rawUrl.trim());
    if (parsed == null) {
      return LocalPageResult(
        requestedUrl: rawUrl,
        finalUrl: rawUrl,
        failure: 'некорректный URL',
      );
    }
    Uri current = parsed;
    final deadline = DateTime.now().add(totalTimeout);
    String? cookie;
    String? referer;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final blocked = await _blockedReason(current, deadline);
      if (blocked != null) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: blocked,
        );
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: 'таймаут локального чтения',
        );
      }
      final headers = <String, String>{
        'User-Agent': _userAgent,
        'Accept': 'text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.5',
        'Accept-Language': 'ru-RU,ru;q=0.9,en;q=0.7',
        if (cookie != null) 'Cookie': cookie,
        if (referer != null) 'Referer': referer,
      };
      final LocalPageResponse resp;
      try {
        resp = await _transport(current, headers, remaining)
            .timeout(remaining);
      } catch (e) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: 'сеть: ${e.runtimeType}',
        );
      }
      // Простой cookie-jar: часть сайтов (Forbes и подобные) ставит
      // cookie на редиректе и без неё снова уводит на заглушку.
      final setCookie = resp.headers['set-cookie'];
      if (setCookie != null && setCookie.isNotEmpty) {
        final pairs = <String>[
          for (final c in setCookie)
            if (c.split(';').first.contains('=')) c.split(';').first.trim(),
        ];
        if (pairs.isNotEmpty) cookie = pairs.join('; ');
      }
      if (_isRedirect(resp.statusCode)) {
        final location = resp.header('location');
        if (location == null || location.trim().isEmpty) {
          return LocalPageResult(
            requestedUrl: rawUrl,
            finalUrl: current.toString(),
            failure: 'редирект без адреса (HTTP ${resp.statusCode})',
          );
        }
        if (hop == maxRedirects) {
          return LocalPageResult(
            requestedUrl: rawUrl,
            finalUrl: current.toString(),
            failure: 'слишком много редиректов',
          );
        }
        referer = current.toString();
        current = current.resolve(location.trim());
        continue;
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: 'HTTP ${resp.statusCode}',
        );
      }
      final contentType =
          (resp.header('content-type') ?? '').toLowerCase();
      final isHtml = contentType.contains('text/html') ||
          contentType.contains('application/xhtml') ||
          contentType.isEmpty;
      final isPlain = contentType.contains('text/plain');
      if (!isHtml && !isPlain) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: 'не текстовая страница ($contentType)',
        );
      }
      final decoded = decodePageBytes(resp.bodyBytes, contentType);
      final extracted = isPlain
          ? ExtractedPageText(title: '', text: _collapse(decoded))
          : extractReadableText(decoded);
      var text = extracted.text.trim();
      var truncated = resp.bodyTruncated;
      if (text.length > maxTextChars) {
        text = text.substring(0, maxTextChars).trimRight();
        truncated = true;
      }
      if (!_looksLikeArticle(text)) {
        return LocalPageResult(
          requestedUrl: rawUrl,
          finalUrl: current.toString(),
          failure: 'страница отдала мало текста '
              '(${text.length} симв.: JS-стена, paywall или заглушка)',
        );
      }
      return LocalPageResult(
        requestedUrl: rawUrl,
        finalUrl: current.toString(),
        text: text,
        title: extracted.title,
        truncated: truncated,
      );
    }
    return LocalPageResult(
      requestedUrl: rawUrl,
      finalUrl: current.toString(),
      failure: 'слишком много редиректов',
    );
  }

  bool _isRedirect(int code) =>
      code == 301 || code == 302 || code == 303 || code == 307 ||
      code == 308;

  /// JS-стены и заглушки отдают мало текста или служебные фразы.
  bool _looksLikeArticle(String text) {
    if (text.length < 300) return false;
    if (text.length < 900) {
      final low = text.toLowerCase();
      const markers = <String>[
        'enable javascript',
        'включите javascript',
        'access denied',
        'доступ запрещ',
        'are you a robot',
        'подтвердите, что вы не робот',
        'captcha',
        'капч',
        'subscribe to continue',
        'оформите подписку, чтобы продолжить',
      ];
      if (markers.any(low.contains)) return false;
    }
    return true;
  }

  /// SSRF-защита: только http/https, без localhost и приватных
  /// диапазонов — в исходном URL и после каждого редиректа. Имя хоста
  /// дополнительно резолвится и проверяется по адресам.
  Future<String?> _blockedReason(Uri url, DateTime deadline) async {
    final scheme = url.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return 'разрешены только http/https ссылки';
    }
    final host = url.host.trim().toLowerCase();
    if (host.isEmpty) return 'в ссылке нет хоста';
    if (isBlockedHostLiteral(host)) {
      return 'локальный или приватный адрес запрещён';
    }
    // Литеральный публичный IP резолвить не нужно.
    if (InternetAddress.tryParse(host) != null) return null;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return 'таймаут локального чтения';
    try {
      final addresses = await _resolver(host).timeout(remaining);
      if (addresses.isEmpty) return 'хост не разрешился';
      if (addresses.any((a) => isPrivateAddress(a.address))) {
        return 'хост ведёт во внутреннюю сеть';
      }
    } catch (_) {
      return 'хост не разрешился';
    }
    return null;
  }

  static Future<LocalPageResponse> _defaultTransport(
    Uri url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    const maxBytes = 3 * 1024 * 1024;
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..userAgent = null;
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(timeout);
      final bytes = <int>[];
      var truncated = false;
      await for (final chunk in response.timeout(timeout)) {
        if (bytes.length + chunk.length > maxBytes) {
          bytes.addAll(chunk.take(maxBytes - bytes.length));
          truncated = true;
          break;
        }
        bytes.addAll(chunk);
      }
      final responseHeaders = <String, List<String>>{};
      response.headers.forEach((name, values) {
        responseHeaders[name.toLowerCase()] = values;
      });
      return LocalPageResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        bodyBytes: bytes,
        bodyTruncated: truncated,
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Литеральный хост, который нельзя читать локально: localhost,
/// приватные/служебные IP и нестандартные числовые формы адреса
/// (2130706433, 0x7f000001, 0177.0.0.1 — обходы через парсеры URL).
bool isBlockedHostLiteral(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  if (host.endsWith('.local') || host.endsWith('.internal')) return true;
  final ip = InternetAddress.tryParse(host);
  if (ip != null) return isPrivateAddress(ip.address);
  // Числовые формы, которые tryParse не признал, но сетевой стек
  // может понять как адрес: одно число, hex, части с ведущими нулями.
  if (RegExp(r'^(0x[0-9a-f]+|\d+)$').hasMatch(host)) return true;
  final parts = host.split('.');
  if (parts.length == 4 &&
      parts.every((p) => RegExp(r'^(0x[0-9a-f]+|\d+)$').hasMatch(p))) {
    return true;
  }
  return false;
}

/// Приватные и служебные диапазоны IPv4/IPv6.
bool isPrivateAddress(String raw) {
  var addr = raw.trim().toLowerCase();
  if (addr.startsWith('::ffff:')) addr = addr.substring(7);
  final v4 = addr.split('.');
  if (v4.length == 4) {
    final nums = v4.map(int.tryParse).toList();
    if (nums.any((n) => n == null || n < 0 || n > 255)) return true;
    final a = nums[0]!, b = nums[1]!;
    if (a == 0 || a == 10 || a == 127) return true;
    if (a == 169 && b == 254) return true; // link-local
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    if (a == 192 && b == 0) return true; // 192.0.0.0/24 служебный
    if (a == 198 && (b == 18 || b == 19)) return true; // benchmarking
    if (a == 198 && b == 51) return true; // TEST-NET-2
    if (a == 203 && b == 0) return true; // TEST-NET-3
    if (a >= 224) return true; // multicast + reserved
    return false;
  }
  // IPv6.
  if (addr == '::' || addr == '::1') return true;
  if (addr.startsWith('fe8') ||
      addr.startsWith('fe9') ||
      addr.startsWith('fea') ||
      addr.startsWith('feb')) {
    return true; // fe80::/10 link-local
  }
  if (addr.startsWith('fc') || addr.startsWith('fd')) {
    // fc00::/7 unique-local; проверяем первый хекстет целиком.
    final first = addr.split(':').first;
    final value = int.tryParse(first, radix: 16);
    if (value != null && value >= 0xfc00 && value <= 0xfdff) return true;
  }
  if (addr.startsWith('ff')) return true; // multicast
  if (addr.startsWith('2001:db8')) return true; // documentation
  return false;
}

class ExtractedPageText {
  final String title;
  final String text;
  const ExtractedPageText({required this.title, required this.text});
}

/// Декодирование тела страницы по charset из заголовка или meta.
String decodePageBytes(List<int> bytes, String contentType) {
  var charset = '';
  final m = RegExp(r'charset=([\w-]+)').firstMatch(contentType);
  if (m != null) charset = m.group(1)!.toLowerCase();
  if (charset.isEmpty) {
    final head = latin1.decode(bytes.take(4096).toList(), allowInvalid: true);
    final meta = RegExp(
      r'''charset\s*=\s*["']?\s*([\w-]+)''',
      caseSensitive: false,
    ).firstMatch(head);
    if (meta != null) charset = meta.group(1)!.toLowerCase();
  }
  switch (charset) {
    case 'windows-1251':
    case 'cp1251':
    case 'x-cp1251':
      return _decodeCp1251(bytes);
    case 'iso-8859-1':
    case 'latin1':
      return latin1.decode(bytes, allowInvalid: true);
    default:
      return utf8.decode(bytes, allowMalformed: true);
  }
}

String _decodeCp1251(List<int> bytes) {
  const high = 'ЂЃ‚ѓ„…†‡€‰Љ‹ЊЌЋЏ'
      'ђ‘’“”•–—�™љ›њќћџ'
      ' ЎўЈ¤Ґ¦§Ё©Є«¬­®Ї'
      '°±Ііґµ¶·ё№є»јЅѕї'
      'АБВГДЕЖЗИЙКЛМНОП'
      'РСТУФХЦЧШЩЪЫЬЭЮЯ'
      'абвгдежзийклмноп'
      'рстуфхцчшщъыьэюя';
  final units = <int>[
    for (final b in bytes) b < 0x80 ? b : high.codeUnitAt(b - 0x80),
  ];
  return String.fromCharCodes(units);
}

/// Дешёвое извлечение читаемого текста из HTML без внешних пакетов:
/// articleBody из JSON-LD, если есть и длинный; иначе тело страницы
/// без script/style/nav/footer-мусора, теги — в переносы строк.
ExtractedPageText extractReadableText(String html) {
  final title = _extractTitle(html);
  final jsonLd = _extractJsonLdArticleBody(html);
  if (jsonLd.length >= 600) {
    return ExtractedPageText(title: title, text: _collapse(jsonLd));
  }
  var body = html;
  final bodyMatch = RegExp(
    r'<body[^>]*>([\s\S]*?)</body>',
    caseSensitive: false,
  ).firstMatch(body);
  if (bodyMatch != null) body = bodyMatch.group(1)!;

  // Если есть <article>/<main> с существенным содержимым — берём его,
  // там меньше навигационного мусора.
  for (final tag in const ['article', 'main']) {
    final m = RegExp(
      '<$tag[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(body);
    if (m != null && _stripTags(m.group(1)!).trim().length >= 600) {
      body = m.group(1)!;
      break;
    }
  }

  body = body.replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ');
  for (final tag in const [
    'script',
    'style',
    'noscript',
    'svg',
    'iframe',
    'form',
    'nav',
    'header',
    'footer',
    'aside',
    'button',
    'select',
    'textarea',
    'input',
  ]) {
    body = body.replaceAll(
      RegExp('<$tag\\b[^>]*>[\\s\\S]*?</$tag>', caseSensitive: false),
      ' ',
    );
    body = body.replaceAll(
      RegExp('<$tag\\b[^>]*/>', caseSensitive: false),
      ' ',
    );
  }
  return ExtractedPageText(title: title, text: _stripTags(body));
}

String _extractTitle(String html) {
  final og = RegExp(
    r'''<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']+)["']''',
    caseSensitive: false,
  ).firstMatch(html);
  if (og != null) return _decodeEntities(og.group(1)!).trim();
  final t = RegExp(
    r'<title[^>]*>([\s\S]*?)</title>',
    caseSensitive: false,
  ).firstMatch(html);
  if (t == null) return '';
  return _collapse(_decodeEntities(_stripTags(t.group(1)!)));
}

String _extractJsonLdArticleBody(String html) {
  final scripts = RegExp(
    r'''<script[^>]+type=["']application/ld\+json["'][^>]*>([\s\S]*?)</script>''',
    caseSensitive: false,
  ).allMatches(html);
  for (final s in scripts) {
    try {
      final decoded = jsonDecode(s.group(1)!.trim());
      final found = _findArticleBody(decoded);
      if (found.isNotEmpty) return found;
    } catch (_) {
      // Битый JSON-LD — просто идём обычным путём.
    }
  }
  return '';
}

String _findArticleBody(dynamic node) {
  if (node is Map) {
    final body = node['articleBody'];
    if (body is String && body.trim().isNotEmpty) return body;
    for (final value in node.values) {
      final found = _findArticleBody(value);
      if (found.isNotEmpty) return found;
    }
  } else if (node is List) {
    for (final value in node) {
      final found = _findArticleBody(value);
      if (found.isNotEmpty) return found;
    }
  }
  return '';
}

String _stripTags(String html) {
  var s = html;
  s = s.replaceAll(
    RegExp(r'<br\s*/?>', caseSensitive: false),
    '\n',
  );
  s = s.replaceAll(
    RegExp(r'<li\b[^>]*>', caseSensitive: false),
    '\n• ',
  );
  s = s.replaceAll(
    RegExp(
      r'</(p|div|section|article|main|h[1-6]|li|ul|ol|tr|blockquote|pre|figure|figcaption|table)>',
      caseSensitive: false,
    ),
    '\n',
  );
  s = s.replaceAll(RegExp(r'<[^>]+>'), ' ');
  s = _decodeEntities(s);
  return _collapse(s);
}

String _collapse(String s) {
  final lines = <String>[];
  for (final raw in s.split('\n')) {
    final line = raw.replaceAll(RegExp(r'[ \t\u00A0]+'), ' ').trim();
    if (line.isEmpty) continue;
    if (lines.isNotEmpty && lines.last == line) continue;
    lines.add(line);
  }
  return lines.join('\n');
}

String _decodeEntities(String s) {
  var out = s.replaceAllMapped(
    RegExp(r'&#x([0-9a-fA-F]+);'),
    (m) => _safeChar(int.tryParse(m.group(1)!, radix: 16)),
  );
  out = out.replaceAllMapped(
    RegExp(r'&#(\d+);'),
    (m) => _safeChar(int.tryParse(m.group(1)!)),
  );
  const named = <String, String>{
    '&nbsp;': ' ',
    '&amp;': '&',
    '&lt;': '<',
    '&gt;': '>',
    '&quot;': '"',
    '&apos;': "'",
    '&#39;': "'",
    '&laquo;': '«',
    '&raquo;': '»',
    '&mdash;': '—',
    '&ndash;': '–',
    '&hellip;': '…',
    '&copy;': '©',
    '&reg;': '®',
    '&deg;': '°',
    '&plusmn;': '±',
    '&times;': '×',
    '&divide;': '÷',
    '&rarr;': '→',
    '&larr;': '←',
    '&bull;': '•',
    '&middot;': '·',
  };
  named.forEach((k, v) => out = out.replaceAll(k, v));
  return out;
}

String _safeChar(int? code) {
  if (code == null || code <= 0 || code > 0x10FFFF) return ' ';
  try {
    return String.fromCharCode(code);
  } catch (_) {
    return ' ';
  }
}
