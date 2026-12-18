// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/model_id_normalizer.dart';

/// L11-voices-from-page: голоса TTS-моделей RouterAI со страницы модели.
///
/// L12-routerai-voices-catalog: с 2026-12-18 каталог RouterAI отдаёт
/// голоса в `supported_tts_voices` — это основной путь, и композер
/// дёргает этот сервис только когда список каталога пуст
/// (`supported_tts_voices: null`, фиксированного списка у модели нет).
/// Тогда запасной источник — страница модели
/// `https://routerai.ru/models/{modelId}`.
/// Страница содержит таблицу параметров, строка `voice`:
/// «Голос синтеза речи. Доступные значения: Zephyr, Puck, Kore, ... .»
///
/// Сервис:
///  - делает GET HTML страницы модели (JavaScript не нужен — таблица
///    приходит в серверном HTML);
///  - парсит строку `voice` («Доступные значения: ...») в исходном
///    порядке, без выдумывания значений;
///  - кэширует результат по `modelId` в памяти и в SharedPreferences
///    с TTL 24 часа;
///  - сетевой сбой/таймаут не ломает экран и НЕ стирает прежний кэш:
///    возвращается устаревший кэш (если он есть), иначе пустой список —
///    UI честно показывает ручной ввод ID голоса.
///
/// Polza-путь не затрагивается: сервис вызывается только для активной
/// TTS-модели провайдера RouterAI.
class RouterAiVoicePageService {
  RouterAiVoicePageService._();

  static const String defaultBaseUrl = 'https://routerai.ru/models';

  /// Базовый URL страниц моделей. Публичное поле — тестовый шов для
  /// локального сервера; в продакшене используется [defaultBaseUrl].
  static String baseUrl = defaultBaseUrl;

  /// Срок свежести кэша: не короче суток.
  static const Duration cacheTtl = Duration(hours: 24);

  static const Duration _fetchTimeout = Duration(seconds: 15);
  static const String _prefsPrefix = 'routerai_voice_page_v1:';

  /// Тестовый шов: подмена HTTP-клиента (MockClient) без реальной сети.
  static http.Client Function()? clientFactory;

  static final Map<String, _VoiceCacheEntry> _memory =
      <String, _VoiceCacheEntry>{};

  static final RegExp _voiceMarker = RegExp(
    r'(?:Доступные[ \t]+значения(?:[ \t]+голоса)?|'
    r'Available[ \t]+values|Possible[ \t]+values)[ \t]*:[ \t]*',
    caseSensitive: false,
  );

  /// Очищает только in-memory кэш (SharedPreferences не трогает).
  /// Используется тестами и при необходимости перечитать кэш с диска.
  static void clearMemoryCache() {
    _memory.clear();
  }

  /// Нормализует идентификатор модели: снимает суффикс `@provider`
  /// (RouterAI его не понимает) и лишние слэши.
  static String normalizeModelId(String raw) {
    var id = raw.trim();
    if (id.isEmpty) return '';
    if (id.contains('@')) id = ModelIdNormalizer.normalize(id);
    id = id.replaceAll(RegExp(r'/+$'), '');
    while (id.startsWith('/')) {
      id = id.substring(1);
    }
    return id.trim();
  }

  /// URL страницы модели. Слэши внутри `modelId` (например,
  /// `google/gemini-3.1-flash-tts-preview`) сохраняются как сегменты
  /// пути — именно такой URL отдаёт живую страницу RouterAI.
  static Uri pageUriFor(String modelId) {
    final id = normalizeModelId(modelId);
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final encoded = id
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return Uri.parse('$base/$encoded');
  }

  /// Возвращает голоса TTS-модели RouterAI со страницы модели.
  ///
  /// Порядок:
  ///  1. свежий кэш в памяти;
  ///  2. свежий кэш в SharedPreferences;
  ///  3. GET HTML страницы модели + парсинг строки `voice`.
  ///
  /// При сетевом сбое возвращает прежний (даже устаревший) кэш, если он
  /// есть, и никогда не стирает его. Если кэша нет — возвращает пустой
  /// список (UI покажет ручной ввод ID голоса).
  static Future<List<String>> voicesForModel(
    String modelId, {
    bool forceRefresh = false,
  }) async {
    final id = normalizeModelId(modelId);
    if (id.isEmpty) return const <String>[];

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _VoiceCacheEntry? cached = _memory[id];

    if (cached == null ||
        forceRefresh ||
        !cached.isFresh(nowMs, cacheTtl)) {
      final fromPrefs = await _readFromPrefs(id);
      if (fromPrefs != null &&
          (cached == null || fromPrefs.fetchedAtMs > cached.fetchedAtMs)) {
        cached = fromPrefs;
      }
    }

    if (!forceRefresh &&
        cached != null &&
        cached.voices.isNotEmpty &&
        cached.isFresh(nowMs, cacheTtl)) {
      _memory[id] = cached;
      return cached.voices;
    }

    if (cached != null && cached.voices.isNotEmpty) {
      // Оставляем в памяти как fallback на случай сетевого сбоя:
      // устаревший кэш НЕ стираем.
      _memory[id] = cached;
    }

    try {
      final fetched = await _fetchFromPage(id);
      if (fetched.isNotEmpty) {
        final entry = _VoiceCacheEntry(
          voices: fetched,
          fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _memory[id] = entry;
        await _writeToPrefs(id, entry);
        return fetched;
      }
    } catch (_) {
      // Сетевой сбой/таймаут/неожиданный формат: экран не ломается,
      // прежний кэш не стирается.
    }

    if (cached != null && cached.voices.isNotEmpty) {
      return cached.voices;
    }
    return const <String>[];
  }

  /// Парсит HTML страницы модели и возвращает список голосов из строки
  /// `voice` («Доступные значения: Zephyr, Puck, Kore.») в исходном
  /// порядке. Строки других параметров (например, `response_format` с
  /// «Доступные значения: mp3, pcm») игнорируются: приоритет у
  /// кандидата, рядом с которым есть контекст «голос»/«синтез речи».
  static List<String> parseVoicesFromHtml(String html) {
    final text = _htmlToText(html);
    if (text.isEmpty) return const <String>[];

    var bestScore = -1;
    var best = const <String>[];

    for (final match in _voiceMarker.allMatches(text)) {
      final voices = _extractAfterMarker(text, match.end);
      if (voices.isEmpty) continue;

      var score = 1;
      final from = match.start > 240 ? match.start - 240 : 0;
      final context = text.substring(from, match.start).toLowerCase();
      final lineStart = context.lastIndexOf('\n');
      final sameLine =
          lineStart >= 0 ? context.substring(lineStart + 1) : context;

      if (sameLine.contains('голос') || sameLine.contains('voice')) {
        score += 50;
      }
      if (sameLine.contains('синтез речи') ||
          sameLine.contains('speech synthesis')) {
        score += 50;
      }
      if (RegExp(r'(^|[^a-zа-я])voice([^a-zа-я]|$)').hasMatch(sameLine)) {
        score += 30;
      }
      if (sameLine.contains('формат') || sameLine.contains('format')) {
        score -= 20;
      }

      if (score > bestScore) {
        bestScore = score;
        best = voices;
      }
    }

    if (bestScore < 0) return const <String>[];
    return best;
  }

  static Future<List<String>> _fetchFromPage(String id) async {
    final client = clientFactory?.call() ?? http.Client();
    try {
      final response = await client
          .get(
            pageUriFor(id),
            headers: const <String, String>{
              'Accept': 'text/html,application/xhtml+xml',
              'Accept-Language': 'ru,en;q=0.9',
            },
          )
          .timeout(_fetchTimeout);
      if (response.statusCode != 200) return const <String>[];
      final html = utf8.decode(response.bodyBytes, allowMalformed: true);
      return parseVoicesFromHtml(html);
    } finally {
      client.close();
    }
  }

  static Future<_VoiceCacheEntry?> _readFromPrefs(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey(id));
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final rawVoices = decoded['voices'];
      if (rawVoices is! List) return null;
      final voices = <String>[];
      for (final item in rawVoices) {
        final value = item == null ? '' : item.toString().trim();
        if (value.isNotEmpty && !voices.contains(value)) {
          voices.add(value);
        }
      }
      if (voices.isEmpty) return null;
      final rawTs = decoded['fetchedAt'];
      final fetchedAtMs = rawTs is num ? rawTs.toInt() : 0;
      return _VoiceCacheEntry(
        voices: voices,
        fetchedAtMs: fetchedAtMs,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeToPrefs(
    String id,
    _VoiceCacheEntry entry,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey(id),
        jsonEncode(<String, dynamic>{
          'voices': entry.voices,
          'fetchedAt': entry.fetchedAtMs,
        }),
      );
    } catch (_) {
      // Ошибка локального хранилища не ломает экран: память уже
      // содержит свежие голоса.
    }
  }

  static String _prefsKey(String id) => '$_prefsPrefix$id';

  /// Разворачивает HTML в текст: убирает script/style, блочные границы
  /// превращает в переводы строк, теги — в пробелы, декодирует entities.
  /// Переводы строк исходника считаются вёрсточными пробелами (HTML
  /// whitespace), поэтому не рвут описание строки `voice`.
  static String _htmlToText(String html) {
    if (html.trim().isEmpty) return '';
    var s = html;

    s = s.replaceAll(
      RegExp(r'<script\b[^>]*>[\s\S]*?</script>', caseSensitive: false),
      ' ',
    );
    s = s.replaceAll(
      RegExp(r'<style\b[^>]*>[\s\S]*?</style>', caseSensitive: false),
      ' ',
    );

    // Исходные переводы строк вёрстки — обычные пробелы.
    s = s.replaceAll(RegExp(r'\r\n?|\n'), ' ');

    // Блочные границы — явные переводы строк.
    s = s.replaceAll(
      RegExp(r'<\s*br\s*/?>', caseSensitive: false),
      '\n',
    );
    s = s.replaceAll(
      RegExp(
        r'</\s*(?:p|div|li|tr|td|th|h[1-6]|section|article|option)\s*>',
        caseSensitive: false,
      ),
      '\n',
    );

    s = s.replaceAll(RegExp(r'<[^>]+>'), ' ');
    s = _decodeEntities(s);
    s = s.replaceAll('\u00a0', ' ');
    s = s.replaceAll(RegExp(r'[ \t\f\v]+'), ' ');
    s = s.replaceAll(RegExp(r' *\n *'), '\n');
    s = s.replaceAll(RegExp(r'\n{2,}'), '\n');
    return s.trim();
  }

  static String _decodeEntities(String input) {
    var s = input;
    s = s.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      if (code == null ||
          code <= 0 ||
          code > 0x10FFFF ||
          (code >= 0xD800 && code <= 0xDFFF)) {
        return m.group(0) ?? '';
      }
      return String.fromCharCode(code);
    });
    s = s.replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      if (code == null ||
          code <= 0 ||
          code > 0x10FFFF ||
          (code >= 0xD800 && code <= 0xDFFF)) {
        return m.group(0) ?? '';
      }
      return String.fromCharCode(code);
    });
    s = s
        .replaceAll('&laquo;', '«')
        .replaceAll('&raquo;', '»')
        .replaceAll('&ndash;', '–')
        .replaceAll('&mdash;', '—')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&');
    return s;
  }

  /// Берёт текст после «Доступные значения:» до конца строки или
  /// предложения (точка/точка с запятой, за которыми пробел/конец).
  /// Точки внутри ID голоса (например, `voice.v1`) не обрывают список.
  static List<String> _extractAfterMarker(String text, int start) {
    if (start < 0 || start >= text.length) return const <String>[];
    final limit = start + 4000 < text.length ? start + 4000 : text.length;
    final buffer = StringBuffer();
    for (var i = start; i < limit; i++) {
      final ch = text[i];
      if (ch == '\n' || ch == '\r') break;
      if (ch == '.' || ch == ';' || ch == '。') {
        final next = i + 1 < text.length ? text[i + 1] : '';
        if (next.isEmpty ||
            next == ' ' ||
            next == '\t' ||
            next == '\n' ||
            next == '\r' ||
            next == ')' ||
            next == '"' ||
            next == '»') {
          break;
        }
      }
      buffer.write(ch);
    }
    return _splitVoiceTokens(buffer.toString());
  }

  static List<String> _splitVoiceTokens(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return const <String>[];
    final out = <String>[];
    for (final part in s.split(RegExp(r'[,;]'))) {
      var token = part.trim();
      if (token.isEmpty) continue;
      token = token.replaceAll(RegExp(r'''^[•·*»«"'`(]+'''), '');
      token = token.replaceAll(RegExp(r'''[»«"'`)]+$'''), '');
      token = token.replaceAll(RegExp(r'\s*\([^)]*\)\s*$'), '');
      token = token.replaceAll(RegExp(r'\.+$'), '').trim();
      if (token.isEmpty) continue;
      if (token == '...' || token == '…') continue;
      if (token.length > 128) continue;
      if (RegExp(r'\s').hasMatch(token)) continue;
      if (!RegExp(r'[A-Za-z0-9А-Яа-яЁё]').hasMatch(token)) continue;
      if (!RegExp(r'^[A-Za-z0-9А-Яа-яЁё._:/@+\-]+$').hasMatch(token)) {
        continue;
      }
      if (!out.contains(token)) out.add(token);
    }
    return out;
  }
}

class _VoiceCacheEntry {
  final List<String> voices;
  final int fetchedAtMs;

  const _VoiceCacheEntry({
    required this.voices,
    required this.fetchedAtMs,
  });

  bool isFresh(int nowMs, Duration ttl) {
    if (fetchedAtMs <= 0) return false;
    return nowMs - fetchedAtMs <= ttl.inMilliseconds;
  }
}
