// R-CHAT-1-provider-search: именованный живой тест чата RouterAI.
//
// R-CHAT-1-T-CLEAN: POST /api/v1/chat/completions уходит с чистым model
//   (без '@provider=...'), без reasoning/reasoning_effort и без
//   невалидного provider-объекта (provider.sort).
// R-CHAT-1-T-SEARCH: в режиме «Провайдер» в массив tools добавляется
//   {"type": "routerai:web_search"} (имя сверено с доками RouterAI,
//   routerai.ru/docs/guides/overview/plugins/web-search), а источники из
//   annotations[].url_citation доходят до чата (StreamChunk.sources ->
//   SourcesReceived -> TextPart.sources).
//
// Полный путь UI -> сервис -> API -> ответ -> UI: реальный ChatService
// направляет запрос на https://routerai.ru/api/v1/chat/completions,
// HTTP перехватывается заглушкой поверх HttpOverrides (как в a6/r_auth_1
// тестах), ответ отдаётся в формате SSE/JSON RouterAI.
//
// R-CHAT-1-provider-search-heal1 (лог CI run 47558967904, шаг 9
// Analyze Code — единственный упавший шаг, ошибки только в ЭТОМ файле):
//  1) _StubResponse не реализовал redirect/connectionInfo интерфейса
//     HttpClientResponse — добавлен noSuchMethod по образцу остальных
//     заглушек файла (_StubHttpClientRequest/_StubHttpClient).
//  2) Поле _headers в _StubHttpClientRequest было типизировано
//     HttpHeaders, поэтому расширение _FlatHeaders на нём не
//     применялось (undefined_method '_flat'), а после смены точки
//     вызова становился неиспользуемым (unused_element). Поле
//     типизировано _StubHttpHeaders, метод _flat перенесён в класс —
//     расширение удалено.
//  3) const-конструктор _StubHttpOverrides вызывал не-const super
//     (HttpOverrides) — const убран.
//  4) Глобальный _responder объявлен _Responder? и не проходил по типу
//     в _StubHttpOverrides(_responder) — добавлен `!` в обеих точках
//     (значение там всегда установлено строкой выше).
//
// R-CHAT-1-provider-search-heal2 (лог CI run 47559218771, шаг 10 Run
// tests, ЕДИНСТВЕННОЕ падение — R-CHAT-1-T-SEARCH, строка 548:
// «Expected: contains 'https://www.cbr.ru/' / Actual: []»): причина
// в ЗАГЛУШКЕ этого файла, а не в продакшене. Заглушка резала
// JSON-объект аннотации на ТРИ отдельных `data:`-строки SSE, каждая
// из которых — НЕВАЛИДНЫЙ JSON. Разбор потока в ChatService._roundOnce
// декодирует КАЖДУЮ `data:`-строку отдельным jsonDecode, а битые строки
// потока намеренно пропускает try/catch («Битая строка потока:
// пропускаем») — аннотации никогда не разбирались, sources оставался
// пустым списком. Формат SSE / OpenAI-совместимого стрима: каждый
// `data:` несёт ЗАВЕРШЁННЫЙ JSON-объект события — разрыв одного JSON
// на несколько `data:`-строк протоколом не предусмотрен. Живой RouterAI
// шлёт delta.annotations завершённым JSON в одном event; тот же парсер
// SearchSourceParser.extractFromMap доказанно разбирает такие
// аннотации (зелёные поисковые тесты Polza). Исправлена ТОЛЬКО
// заглушка T-SEARCH: аннотации url_citation приходят одним валидным
// `data:`-событием. Проверки теста и продакшен-код не менялись.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/search/search_strategy.dart';
import '../lib/services/chat_service.dart';

// ---------------------------------------------------------------------------
// Заглушка HTTP (dart:io поверх HttpOverrides): перехватывает запросы
// ChatService и отдаёт подготовленный ответ. Сигнатуры членов сверены
// с api.dart.dev (stable/latest/dart-io).
// ---------------------------------------------------------------------------

class _CapturedRequest {
  final Uri uri;
  final Map<String, String> headers;
  final String body;

  const _CapturedRequest(this.uri, this.headers, this.body);
}

class _StubResult {
  final int statusCode;
  final String body;

  const _StubResult(this.statusCode, this.body);
}

typedef _Responder = _StubResult Function(_CapturedRequest request);

_Responder? _responder;
_CapturedRequest? _lastRequest;

class _StubHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  String _key(String name) => name.toLowerCase();

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values.putIfAbsent(_key(name), () => <String>[]).add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[_key(name)] = <String>[value.toString()];
  }

  @override
  void removeAll(String name) => _values.remove(_key(name));

  @override
  void remove(String name, Object value) {
    _values[_key(name)]?.remove(value.toString());
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  @override
  String? value(String name) {
    final v = _values[_key(name)];
    return (v == null || v.isEmpty) ? null : v.first;
  }

  @override
  ContentType? get contentType => ContentType.json;

  @override
  set contentType(ContentType? value) {}

  /// Плоское представление для фиксации запроса (heal1: метод перенесён
  /// из расширения в класс — поле _headers в запросе типизировано этим
  /// классом, и именно через него заголовки попадают в _CapturedRequest).
  Map<String, String> flat() => <String, String>{
        for (final e in _values.entries) e.key: e.value.join(', '),
      };

  /// Прочие члены интерфейса HttpHeaders (chunkedTransferEncoding,
  /// contentLength, host, port, даты, noFolding, clear) заглушкой не
  /// используются потребителями ответа — заглушки достаточно.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubResponse extends Stream<List<int>> implements HttpClientResponse {
  _StubResponse(this._statusCode, this._body);

  final int _statusCode;
  final String _body;
  final HttpHeaders _headers = _StubHttpHeaders();

  @override
  int get statusCode => _statusCode;

  @override
  String get reasonPhrase => '';

  @override
  int get contentLength => utf8.encode(_body).length;

  @override
  HttpHeaders get headers => _headers;

  @override
  bool get persistentConnection => false;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.compressed;

  @override
  bool get isRedirect => false;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  X509Certificate? get certificate => null;

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  Future<Socket> detachSocket() =>
      Future<Socket>.error(StateError('detachSocket не поддерживается'));

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(
      <List<int>>[utf8.encode(_body)],
    ).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  /// heal1: redirect/connectionInfo интерфейса HttpClientResponse
  /// потребителями ответа не вызываются — заглушки достаточно
  /// (тот же паттерн, что у _StubHttpClientRequest/_StubHttpClient).
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpClientRequest implements HttpClientRequest {
  _StubHttpClientRequest(this._uri, this._responder);

  final Uri _uri;
  final _Responder _responder;
  final List<int> _buffer = <int>[];

  /// heal1: конкретный тип вместо HttpHeaders — метод flat() доступен
  /// без приведения, расширение больше не нужно.
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final Completer<HttpClientResponse> _done = Completer<HttpClientResponse>();

  @override
  HttpHeaders get headers => _headers;

  @override
  Uri get uri => _uri;

  @override
  Future<HttpClientResponse> get done => _done.future;

  @override
  void add(List<int> data) => _buffer.addAll(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      _buffer.addAll(chunk);
    }
  }

  @override
  void write(Object? object) =>
      _buffer.addAll(utf8.encode(object?.toString() ?? ''));

  @override
  Future<HttpClientResponse> close() {
    final captured = _CapturedRequest(
      _uri,
      _headers.flat(),
      utf8.decode(_buffer),
    );
    _lastRequest = captured;
    final result = _responder(captured);
    final response = _StubResponse(result.statusCode, result.body);
    if (!_done.isCompleted) _done.complete(response);
    return Future<HttpClientResponse>.value(response);
  }

  @override
  Encoding get encoding => utf8;

  @override
  set encoding(Encoding? value) {}

  @override
  bool get followRedirects => true;

  @override
  set followRedirects(bool? value) {}

  @override
  int get maxRedirects => 5;

  @override
  set maxRedirects(int? value) {}

  @override
  bool get persistentConnection => true;

  @override
  set persistentConnection(bool? value) {}

  @override
  bool get bufferOutput => true;

  @override
  set bufferOutput(bool? value) {}

  @override
  int get contentLength => _buffer.length;

  @override
  set contentLength(int value) {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  /// Прочие члены интерфейса HttpClientRequest (method, cookies,
  /// connectionInfo, redirect) не читаются потребителями запроса.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpClient implements HttpClient {
  _StubHttpClient(this._responder);

  final _Responder _responder;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future<HttpClientRequest>.value(
        _StubHttpClientRequest(url, _responder),
      );

  @override
  void close({bool force = false}) {}

  /// Прочие члены интерфейса HttpClient (open/post/put/delete/head,
  /// credentials, таймауты) не вызываются путь openUrl + close.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpOverrides extends HttpOverrides {
  _StubHttpOverrides(this.responder);

  final _Responder responder;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _StubHttpClient(responder);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Поиск выключен по умолчанию (T-CLEAN): режим 'off' — ни один
    // механизм поиска не добавляет tools в тело запроса.
    settings.setSearchMode('off');
    settings.setWebSearch(true);
    // Детерминированность: эвристика нативного поиска не читает каталог.
    ChatService.nativeSearchProbe = (_)
        => false;
  });

  tearDown(() {
    ChatService.nativeSearchProbe = null;
    _responder = null;
    _lastRequest = null;
    HttpOverrides.global = null;
  });

  group('R-CHAT-1: payload-хелперы (форматы RouterAI)', () {
    test('reasoning: RouterAI использует {"reasoning": {"effort": ...}}',
        () {
      final payload = ChatService.reasoningPayloadForTest(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'openai/gpt-4o',
        reasoningEffort: 'high',
      );
      expect(
        payload,
        equals(<String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'high'},
        }),
        reason: 'в supported_parameters RouterAI параметр — reasoning '
            '(OpenRouter-совместимый формат), а не reasoning_effort',
      );
    });

    test('reasoning: у модели без уровней в каталоге ничего не уходит',
        () {
      // В GET /api/v1/models у моделей RouterAI нет объекта reasoning:
      // контроллер выставит reasoningEffort == '' — блок не отправляется.
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'openai/gpt-4o',
        ),
        isEmpty,
      );
    });

    test('providerSelectionPayload: для RouterAI provider.sort не уходит',
        () {
      // Сортировка по умолчанию ('price') у RouterAI работает нативно
      // через стандартную балансировку — поле provider.sort невалидно.
      expect(
        ChatService.providerSelectionPayload('https://routerai.ru/api/v1'),
        isEmpty,
      );
    });

    test('builtinSearchTools: режим «Провайдер» -> routerai:web_search',
        () {
      final tools = ChatService.builtinSearchTools(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'openai/gpt-4o',
        searchEnabled: true,
        mode: SearchMode.provider,
        webSearchSupported: false,
      );
      expect(
        tools.map((t) => t['type']),
        contains('routerai:web_search'),
        reason: 'имя сверено с routerai.ru/docs/guides/overview/'
            'plugins/web-search',
      );
    });

    test('builtinSearchTools: «нативный» без нативного поиска -> провайдер',
        () {
      final tools = ChatService.builtinSearchTools(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'openai/gpt-4o',
        searchEnabled: true,
        mode: SearchMode.native,
        webSearchSupported: false,
      );
      expect(
        tools.map((t) => t['type']),
        contains('routerai:web_search'),
      );
    });

    test('builtinSearchTools: поиск выключен -> инструментов нет', () {
      final tools = ChatService.builtinSearchTools(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'openai/gpt-4o',
        searchEnabled: false,
        mode: SearchMode.off,
        webSearchSupported: false,
      );
      expect(tools, isEmpty);
    });
  });

  group('R-CHAT-1: живой путь UI -> сервис -> API -> ответ -> UI', () {
    test('R-CHAT-1-T-CLEAN: чистый model, без reasoning и provider.sort',
        () async {
      _responder = (req) => _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'choices': [
                {
                  'message': {'content': 'Привет!'},
                  'finish_reason': 'stop',
                }
              ],
              'usage': {'total_tokens': 10},
            }),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final result = await service.sendMessageResult(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        // Суффикс '@provider=...' приходит из Polza-каталога — RouterAI
        // такое не понимает, наружу должен уйти базовый идентификатор.
        model: 'openai/gpt-4o@provider=openai',
        messages: const <Map<String, dynamic>>[
          {'role': 'user', 'content': 'Привет'},
        ],
        reasoningEffort: null,
      );

      expect(result.text, 'Привет!');
      expect(_lastRequest, isNotNull, reason: 'запрос должен быть отправлен');
      expect(_lastRequest!.uri.host, 'routerai.ru');
      expect(_lastRequest!.uri.path, endsWith('/chat/completions'));

      final body =
          jsonDecode(_lastRequest!.body) as Map<String, dynamic>;
      // Чистый model без '@provider='.
      expect(
        body['model'],
        'openai/gpt-4o',
        reason: 'суффикс @provider= отрезается ModelIdNormalizer',
      );
      // Нет невалидного provider-объекта (provider.sort).
      expect(
        body.containsKey('provider'),
        isFalse,
        reason: 'provider.sort RouterAI не принимает — сортировка по цене '
            'работает нативно',
      );
      // Нет ни объекта reasoning, ни плоского reasoning_effort.
      expect(body.containsKey('reasoning'), isFalse);
      expect(body.containsKey('reasoning_effort'), isFalse);
      // Нет Polza-специфичного нативного поиска.
      expect(body.containsKey('web_search_options'), isFalse);
      expect(body.containsKey('plugins'), isFalse);
    });

    test('R-CHAT-1-T-SEARCH: routerai:web_search в tools + url_citation в '
        'sources', () async {
      // heal2: каждое `data:` SSE — ЗАВЕРШЁННЫЙ JSON-объект события.
      // Прежняя заглушка резала JSON аннотации на три `data:`-строки:
      // jsonDecode каждой падал, битая строка молча пропускалась
      // try/catch разбора потока, sources оставались пустыми.
      _responder = (req) => _StubResult(
            200,
            [
              'data: {"choices":[{"delta":{"content":"Курс доллара: 92,5 '
                  'руб."}}]}',
              // Аннотации url_citation одним валидным `data:`-событием —
              // так их шлёт живой RouterAI (OpenAI-совместимый SSE):
              // delta.annotations -> SearchSourceParser.extractFromMap.
              'data: {"choices":[{"delta":{"annotations":['
                  '{"type":"url_citation","url_citation":{"url":'
                  '"https://www.cbr.ru/","title":"ЦБ РФ",'
                  '"content":"Официальный курс"}}]}}]}',
              'data: [DONE]',
              '',
            ].join('\n'),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      // Дано: активно подключение RouterAI, включён поиск в режиме
      // «Провайдер».
      settings.setSearchMode('provider');
      settings.setWebSearch(true);

      final service = ChatService();
      final chunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: const <Map<String, dynamic>>[
          {'role': 'user', 'content': 'Какой курс доллара сейчас?'},
        ],
        stream: true,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }

      expect(_lastRequest, isNotNull);
      final body = jsonDecode(_lastRequest!.body) as Map<String, dynamic>;

      // Серверный инструмент поиска RouterAI в массиве tools.
      final tools =
          (body['tools'] as List).cast<Map<String, dynamic>>();
      expect(
        tools.any((t) => t['type'] == 'routerai:web_search'),
        isTrue,
        reason: 'имя сверено с routerai.ru/docs/guides/overview/'
            'plugins/web-search',
      );
      // Legacy-путь (web_search = true / web_search_options) не запускается.
      expect(body.containsKey('web_search_options'), isFalse);
      expect(
        body.keys.any((k) => k == 'web_search'),
        isFalse,
      );

      // Ответ: источники из annotations[].url_citation дошли до чата
      // (TextPart.sources собирается из StreamChunk.sources).
      final sources = <String>[];
      var text = '';
      for (final c in chunks) {
        sources.addAll(c.sources);
        text += c.content;
      }
      expect(text, contains('Курс доллара'));
      expect(
        sources,
        contains('https://www.cbr.ru/'),
        reason: 'аннотации url_citation RouterAI разбираются тем же '
            'SearchSourceParser.extractFromMap',
      );
    });
  });
}
