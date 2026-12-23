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
//
// L2-routerai-cost-reasoning (2026-12-06): по докам RouterAI usage
// ответа чата содержит только токены, а фактическая стоимость — через
// GET /api/v1/generation?id=<X-Generation-Id> (поле total_cost, рубли;
// заголовок X-Generation-Id в ответе чата). Новая группа «L2»:
//  - L2-T-COST-STREAM: стрим — usage дооборудуется total_cost + RUB
//    (сумма ровно как у провайдера, без пересчёта по курсу), а текст
//    reasoning из delta.reasoning_content доходит до чата;
//  - L2-T-COST-NONSTREAM: не-стрим — message.reasoning_content и
//    total_cost доходят до результата;
//  - L2-T-REASONING-STREAM-FIELD: альтернативные формы reasoning
//    (delta.reasoning строкой, message.reasoning map-ом) разбираются;
//  - L2-T-NO-COST-HONEST: без X-Generation-Id (или при сбое /generation)
//    стоимость НЕ выдумывается — usage остаётся токенами, а
//    MessageCost.formatted даёт честное «Стоимость неизвестна».
//
// L5-routerai-search-modes (2026-12-06): новая группа «L5»:
//  - L5-T-PROVIDER: режим «провайдер» — серверный инструмент
//    routerai:web_search уходит с ДОКУМЕНТИРОВАННЫМ движком Exa
//    (parameters.engine == 'exa'), источники url_citation рендерятся;
//  - L5-T-PROVIDER-ERROR (+NONSTREAM): ошибка инструмента поиска
//    (HTTP 200 с {"error": {...}} / SSE-событие {"error": {...}})
//    доставляется пользователю как ChatServiceException (карточка
//    ошибки в чате), а не выглядит «молча штатной»;
//  - L5-T-NATIVE-HAIKU: «нативный» у модели без нативного поиска
//    (anthropic haiku 5.5) откатывается в «провайдера» с реальным
//    поиском; у модели С нативным поиском режим не меняется.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/models/message_part.dart';
import '../lib/core/search/search_strategy.dart';
import '../lib/services/chat_service.dart';

// ---------------------------------------------------------------------------
// Заглушка HTTP (dart:io поверх HttpOverrides): перехватывает запросы
// ChatService и отдаёт подготовленный ответ. Сигнатуры членов сверены
// с api.dart.dev (stable/latest/dart-io).
// ---------------------------------------------------------------------------

class _CapturedRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;

  const _CapturedRequest(this.method, this.uri, this.headers, this.body);
}

class _StubResult {
  final int statusCode;
  final String body;

  /// Заголовки ответа (L2: X-Generation-Id для запроса стоимости).
  final Map<String, String>? headers;

  const _StubResult(this.statusCode, this.body, {this.headers});
}

typedef _Responder = _StubResult Function(_CapturedRequest request);

_Responder? _responder;
_CapturedRequest? _lastRequest;
final List<_CapturedRequest> _requests = <_CapturedRequest>[];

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
  _StubResponse(this._statusCode, this._body, [Map<String, String>? headers])
      : _headers = _StubHttpHeaders() {
    headers?.forEach((name, value) => _headers.set(name, value));
  }

  final int _statusCode;
  final String _body;
  final HttpHeaders _headers;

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
  _StubHttpClientRequest(this._method, this._uri, this._responder);

  final String _method;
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
      _method,
      _uri,
      _headers.flat(),
      utf8.decode(_buffer),
    );
    _lastRequest = captured;
    _requests.add(captured);
    final result = _responder(captured);
    final response = _StubResponse(result.statusCode, result.body, result.headers);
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
        _StubHttpClientRequest(method, url, _responder),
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
    _requests.clear();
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
      // через стандартный алгоритм балансировки — поле provider.sort невалидно.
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

  group('L2-routerai-cost-reasoning: стоимость и reasoning RouterAI', () {
    const messages = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'Сравни монолит и микросервисы'},
    ];

    test('L2-T-COST-STREAM: usage дооборудуется total_cost (GET /generation), '
        'reasoning_content доходит до чата', () async {
      const sse = <String>[
        'data: {"choices":[{"delta":{"reasoning_content":"Сначала сравню "}}]}',
        'data: {"choices":[{"delta":{"reasoning_content":"варианты."}}]}',
        'data: {"choices":[{"delta":{"content":"Ответ: монолит"}}]}',
        'data: {"choices":[{"delta":{},"finish_reason":"stop"}]}',
        'data: {"choices":[],"usage":{"prompt_tokens":12,'
            '"completion_tokens":34,"total_tokens":46}}',
        'data: [DONE]',
      ];
      _responder = (req) {
        // Документированный запрос стоимости RouterAI:
        // GET /api/v1/generation?id=<X-Generation-Id> -> total_cost (RUB).
        if (req.method == 'GET' && req.uri.path.endsWith('/generation')) {
          return _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'id': 'gen-l2-1',
              'total_cost': 4.35,
            }),
          );
        }
        return _StubResult(
          200,
          sse.join('\n'),
          headers: <String, String>{'X-Generation-Id': 'gen-l2-1'},
        );
      };
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final chunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: true,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }

      // Два запроса: чат (POST) + документированный запрос стоимости.
      expect(_requests.length, 2);
      final genReqs =
          _requests.where((r) => r.method == 'GET').toList();
      expect(genReqs, hasLength(1));
      expect(genReqs.single.uri.host, 'routerai.ru');
      expect(genReqs.single.uri.path, endsWith('/generation'));
      expect(
        genReqs.single.uri.queryParameters['id'],
        'gen-l2-1',
        reason: 'идентификатор — из заголовка ответа X-Generation-Id',
      );

      // Usage доходит одним чанком, уже с фактической суммой.
      final usageChunks = chunks.where((c) => c.usage != null).toList();
      expect(usageChunks, hasLength(1));
      final usage = usageChunks.single.usage!;
      expect(usage['total_cost'], 4.35);
      expect(usage['currency'], 'RUB');

      // Сумма ровно как у провайдера — без пересчёта по курсу доллара.
      final cost = MessageCost.fromUsage(usage);
      expect(cost, isNotNull);
      expect(cost!.cost, 4.35);
      expect(cost.currency, 'RUB');
      expect(cost.formatted, '4,35 ₽');
      expect(cost.formatted.contains(r'$'), isFalse);

      // Текст размышлений из delta.reasoning_content дошёл до чата.
      final reasoning = chunks.map((c) => c.reasoning).join();
      expect(reasoning, 'Сначала сравню варианты.');
    });

    test('L2-T-COST-NONSTREAM: не-стрим — reasoning_content и total_cost '
        'доходят до результата', () async {
      _responder = (req) {
        if (req.method == 'GET' && req.uri.path.endsWith('/generation')) {
          return _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'id': 'gen-l2-2',
              'total_cost': 2.52,
            }),
          );
        }
        return _StubResult(
          200,
          jsonEncode(<String, dynamic>{
            'choices': [
              {
                'message': {
                  'content': 'Итог: минусы перевешивают.',
                  'reasoning_content': 'Взвешиваю плюсы и минусы.',
                },
                'finish_reason': 'stop',
              }
            ],
            'usage': {
              'prompt_tokens': 12,
              'completion_tokens': 34,
            },
          }),
          headers: <String, String>{'X-Generation-Id': 'gen-l2-2'},
        );
      };
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final chunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: false,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }

      expect(_requests.length, 2);

      // Reasoning из message.reasoning_content в не-стриме.
      final finalChunk = chunks.last;
      expect(finalChunk.reasoning, contains('Взвешиваю плюсы'));

      // Usage с фактической суммой (без курса) доходит до результата.
      final usage = finalChunk.usage!;
      expect(usage['total_cost'], 2.52);
      expect(usage['currency'], 'RUB');
      final cost = MessageCost.fromUsage(usage);
      expect(cost, isNotNull);
      expect(cost!.cost, 2.52);
      expect(cost.currency, 'RUB');
      expect(cost.formatted, '2,52 ₽');
    });

    test('L2-T-REASONING-STREAM-FIELD: delta.reasoning (строка) и '
        'message.reasoning (map) разбираются', () async {
      // Стрим: reasoning передаётся полем delta.reasoning строкой.
      const sse = <String>[
        'data: {"choices":[{"delta":{"reasoning":"План: сравнить "}}]}',
        'data: {"choices":[{"delta":{"reasoning":"и выбрать."}}]}',
        'data: {"choices":[{"delta":{"content":"Монолит."}}]}',
        'data: [DONE]',
      ];
      _responder = (req) => _StubResult(200, sse.join('\n'));
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final streamChunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: true,
        reasoningEffort: null,
      )) {
        streamChunks.add(c);
      }
      expect(
        streamChunks.map((c) => c.reasoning).join(),
        'План: сравнить и выбрать.',
      );

      // Не-стрим: reasoning как map {text: ...} — тоже доходит.
      _responder = (req) => _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'choices': [
                {
                  'message': {
                    'content': 'Монолит.',
                    'reasoning': {
                      'text': 'План: сравнить и выбрать.',
                    },
                  },
                  'finish_reason': 'stop',
                }
              ],
            }),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final nonStreamChunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: false,
        reasoningEffort: null,
      )) {
        nonStreamChunks.add(c);
      }
      expect(nonStreamChunks.last.reasoning, 'План: сравнить и выбрать.');
    });

    test('L2-T-NO-COST-HONEST: без X-Generation-Id стоимость не выдумывается',
        () async {
      _responder = (req) => _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'choices': [
                {
                  'message': {'content': 'Готово'},
                  'finish_reason': 'stop',
                }
              ],
              'usage': {
                'prompt_tokens': 10,
                'completion_tokens': 5,
              },
            }),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final chunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: false,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }

      // Только запрос чата: без X-Generation-Id стоимость не запрашивается.
      expect(_requests.length, 1);
      expect(_requests.single.method, 'POST');

      // Usage остался токенами: никакой суммы не придумано.
      final usage = chunks.last.usage!;
      expect(usage.containsKey('cost'), isFalse);
      expect(usage.containsKey('total_cost'), isFalse);
      final cost = MessageCost.fromUsage(usage, providerCurrency: 'RUB');
      expect(cost, isNotNull);
      expect(cost!.cost, isNull);
      expect(cost.promptTokens, 10);
      expect(cost.completionTokens, 5);
      // Честное состояние: неизвестная сумма не подменяется нулём.
      expect(cost.formatted, 'Стоимость неизвестна');
    });

    test('L2-T-NO-COST-HONEST-2: сбой /generation не подменяет стоимость',
        () async {
      _responder = (req) {
        if (req.method == 'GET' && req.uri.path.endsWith('/generation')) {
          return _StubResult(500, '{"error":{"message":"boom"}}');
        }
        return _StubResult(
          200,
          jsonEncode(<String, dynamic>{
            'choices': [
              {
                'message': {'content': 'Готово'},
                'finish_reason': 'stop',
              }
            ],
            'usage': {
              'prompt_tokens': 10,
              'completion_tokens': 5,
            },
          }),
          headers: <String, String>{'X-Generation-Id': 'gen-l2-404'},
        );
      };
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      final service = ChatService();
      final chunks = <StreamChunk>[];
      await for (final c in service.sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-routerai-test-key',
        model: 'openai/gpt-4o',
        messages: messages,
        stream: false,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }

      // Запрос стоимости выполнялся, провайдер ответил 500 дважды
      // (L22: один повтор при 5xx, дальше не висим).
      expect(_requests.length, 3);

      // Usage не изменён: сумму нельзя выдумать, валюту — тоже.
      final usage = chunks.last.usage!;
      expect(usage.containsKey('total_cost'), isFalse);
      expect(usage['currency'], isNull);
      expect(usage['_cost_diag'], contains('HTTP 500'));
      final cost = MessageCost.fromUsage(usage, providerCurrency: 'RUB');
      expect(cost, isNotNull);
      expect(cost!.cost, isNull);
      expect(cost.promptTokens, 10);
      expect(cost.completionTokens, 5);
      expect(cost.formatted, 'Стоимость неизвестна');
    });
  });

  group('L5-routerai-search-modes: провайдер-поиск и гейтинг нативного', () {
    test('L5-T-PROVIDER: режим «провайдер» — движок Exa и источники в чате',
        () async {
      ChatService.nativeSearchProbe = (_) => false;
      const sse = <String>[
        'data: {"choices":[{"delta":{"content":"Курс доллара: 92,5 руб."}}]}',
        'data: {"choices":[{"delta":{"annotations":['
            '{"type":"url_citation","url_citation":{"url":'
            '"https://www.cbr.ru/","title":"ЦБ РФ",'
            '"content":"Официальный курс"}}]}}]}',
        'data: [DONE]',
        '',
      ];
      _responder = (req) => _StubResult(200, sse.join('\n'));
      HttpOverrides.global = _StubHttpOverrides(_responder!);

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

      // Тело запроса: серверный инструмент с документированным движком.
      expect(_lastRequest, isNotNull);
      final body = jsonDecode(_lastRequest!.body) as Map<String, dynamic>;
      final tools =
          (body['tools'] as List).cast<Map<String, dynamic>>();
      final searchTool = tools
          .firstWhere((t) => t['type'] == 'routerai:web_search');
      expect(
        (searchTool['parameters'] as Map)['engine'],
        'exa',
        reason: 'дефолтный движок native выполняется инструментами '
            'провайдера модели (Anthropic/OpenAI/Perplexity/xAI) и у '
            'моделей без нативного веб-поиска МОЛЧА не ищет — ответ 200 '
            'без аннотаций и без ошибки (живой тест L5: «молча НИЧЕГО»). '
            'Движок exa — документированный собственный движок RouterAI, '
            'выполняется для любой модели',
      );

      // Ответ: источники — реальные цитаты под ответом, а не пустой
      // результат.
      final sources = <String>[];
      for (final c in chunks) {
        sources.addAll(c.sources);
      }
      expect(
        sources,
        contains('https://www.cbr.ru/'),
        reason: 'источники url_citation RouterAI доходят до чата '
            '(StreamChunk.sources -> SourcesReceived -> TextPart.sources)',
      );
    });

    test('L5-T-PROVIDER-ERROR: ошибка инструмента поиска — карточка ошибки, '
        'не молчание (стрим)', () async {
      _responder = (req) => _StubResult(
            200,
            [
              'data: {"error":{"message":"web search failed: '
                  'engine quota exceeded"}}',
              'data: [DONE]',
              '',
            ].join('\n'),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      settings.setSearchMode('provider');
      settings.setWebSearch(true);

      final service = ChatService();
      Object? caught;
      try {
        await for (final _ in service.sendMessage(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'sk-routerai-test-key',
          model: 'openai/gpt-4o',
          messages: const <Map<String, dynamic>>[
            {'role': 'user', 'content': 'Какой курс доллара сейчас?'},
          ],
          stream: true,
          reasoningEffort: null,
        )) {
          // Потребляем поток до конца.
        }
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<ChatServiceException>(),
          reason: 'падение инструмента провайдера НИКОГДА не выглядит '
              'штатным пустым ответом — оно доходит до карточки ошибки');
      expect(
        (caught as ChatServiceException).message,
        contains('web search failed'),
      );
    });

    test('L5-T-PROVIDER-ERROR-NONSTREAM: HTTP 200 с {"error": ...} без '
        'choices — понятная ошибка, а не пустой ответ', () async {
      _responder = (req) => _StubResult(
            200,
            jsonEncode(<String, dynamic>{
              'error': <String, dynamic>{
                'message': 'web search failed: engine quota exceeded',
              },
            }),
          );
      HttpOverrides.global = _StubHttpOverrides(_responder!);

      settings.setSearchMode('provider');
      settings.setWebSearch(true);

      final service = ChatService();
      Object? caught;
      try {
        await for (final _ in service.sendMessage(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'sk-routerai-test-key',
          model: 'openai/gpt-4o',
          messages: const <Map<String, dynamic>>[
            {'role': 'user', 'content': 'Какой курс доллара сейчас?'},
          ],
          stream: false,
          reasoningEffort: null,
        )) {
          // Потребляем поток до конца.
        }
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<ChatServiceException>());
      expect(
        (caught as ChatServiceException).message,
        contains('web search failed'),
      );
    });

    test('L5-T-NATIVE-HAIKU: нативный режим у модели без нативного поиска '
        'откатывается в «провайдера» с реальным поиском', () {
      ChatService.nativeSearchProbe = (_) => false;
      const baseUrl = 'https://routerai.ru/api/v1';
      const model = 'anthropic/haiku-5.5';
      final effective = ChatService.effectiveSearchMode(
        baseUrl: baseUrl,
        model: model,
        mode: SearchMode.native,
      );
      expect(
        effective,
        SearchMode.provider,
        reason: 'то же правило, что и в фиксе Polza: «нативный» у модели '
            'без нативного поиска откатывается в «провайдера»',
      );
      final tools = ChatService.builtinSearchTools(
        baseUrl: baseUrl,
        model: model,
        searchEnabled: true,
        mode: effective,
        webSearchSupported: false,
      );
      final searchTool =
          tools.firstWhere((t) => t['type'] == 'routerai:web_search');
      expect(
        (searchTool['parameters'] as Map)['engine'],
        'exa',
        reason: 'после отката модель получает РЕАЛЬНЫЙ серверный поиск '
            '(движок Exa), а не имитацию ссылками',
      );
    });

    test('L5-T-NATIVE-HAIKU-SUPPORTED: у модели с нативным поиском режим '
        'и капсула поиска не меняются', () {
      ChatService.nativeSearchProbe = (_) => true;
      const baseUrl = 'https://routerai.ru/api/v1';
      const model = 'perplexity/sonar-pro';
      expect(
        ChatService.effectiveSearchMode(
          baseUrl: baseUrl,
          model: model,
          mode: SearchMode.native,
        ),
        SearchMode.native,
        reason: 'капсула/режим поиска без изменений, когда модель '
            'выбранный режим поддерживает',
      );
      final tools = ChatService.builtinSearchTools(
        baseUrl: baseUrl,
        model: model,
        searchEnabled: true,
        mode: SearchMode.native,
        webSearchSupported: false,
      );
      final searchTool =
          tools.firstWhere((t) => t['type'] == 'routerai:web_search');
      expect(
        (searchTool['parameters'] as Map)['engine'],
        'native',
        reason: 'документированный движок native — поиск инструментами '
            'провайдера модели; раньше ветка ничего не отправляла и '
            'поиск не выполнялся молча',
      );
    });
  });

  group('L22-routerai-chat-cost: рубли под ответом RouterAI', () {
    const messages = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'Подготовь к экзамену'},
    ];

    Future<List<StreamChunk>> runChat() async {
      HttpOverrides.global = _StubHttpOverrides(_responder!);
      final chunks = <StreamChunk>[];
      await for (final c in ChatService().sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-test',
        model: 'amazon/ergo-1.0',
        messages: messages,
        stream: true,
        reasoningEffort: null,
      )) {
        chunks.add(c);
      }
      return chunks;
    }

    test('L22-T-USAGE-COST: usage.cost без currency — рубли, без /generation',
        () async {
      const sse = <String>[
        'data: {"id":"gen-live-1","choices":[{"delta":{"content":"Ответ"}}]}',
        'data: {"choices":[],"usage":{"prompt_tokens":4000,'
            '"completion_tokens":722,"total_tokens":4722,"cost":1.87}}',
        'data: [DONE]',
      ];
      _responder = (req) => _StubResult(200, sse.join('\n'));
      final chunks = await runChat();
      expect(_requests.where((r) => r.method == 'GET'), isEmpty,
          reason: 'сумма уже в usage — второй запрос не нужен');
      final usage = chunks.singleWhere((c) => c.usage != null).usage!;
      expect(usage['currency'], 'RUB');
      final cost = MessageCost.fromUsage(usage);
      expect(cost!.cost, 1.87);
      expect(cost.formatted, '1,87 ₽');
      expect(cost.diagnostic, contains('usage'));
      // Диагностика переживает сохранение в сообщение.
      final restored = MessageCost.fromJson(cost.toJson());
      expect(restored.diagnostic, cost.diagnostic);
    });

    test('L22-T-ZERO-RETRY: cost=0 не факт, total_cost в data.* строкой',
        () async {
      const sse = <String>[
        'data: {"choices":[{"delta":{"content":"Ответ"}}]}',
        'data: {"choices":[],"usage":{"prompt_tokens":10,'
            '"completion_tokens":5,"cost":0}}',
        'data: [DONE]',
      ];
      var genCalls = 0;
      _responder = (req) {
        if (req.method == 'GET') {
          genCalls++;
          return _StubResult(
              200,
              genCalls == 1
                  ? '{"data":{"total_cost":0}}'
                  : '{"data":{"total_cost":"1,25"}}');
        }
        return _StubResult(200, sse.join('\n'),
            headers: <String, String>{'X-Generation-Id': 'gen-zero'});
      };
      final chunks = await runChat();
      final usage = chunks.singleWhere((c) => c.usage != null).usage!;
      expect(usage['total_cost'], 1.25);
      expect(usage['currency'], 'RUB');
      expect(genCalls, 2, reason: 'ноль — ещё не посчитано, повторяем');
    });

    test('L22-T-ID-CANDIDATES: заголовок 404, id чанка даёт data.usage.cost',
        () async {
      const sse = <String>[
        'data: {"id":"gen-real","choices":[{"delta":{"content":"Ответ"}}]}',
        'data: {"choices":[],"usage":{"prompt_tokens":10,'
            '"completion_tokens":5}}',
        'data: [DONE]',
      ];
      _responder = (req) {
        if (req.method == 'GET') {
          return req.uri.queryParameters['id'] == 'gen-real'
              ? _StubResult(200, '{"data":{"usage":{"cost":2.5}}}')
              : _StubResult(404, '{"error":"not found"}');
        }
        return _StubResult(200, sse.join('\n'),
            headers: <String, String>{'X-Generation-Id': 'gen-wrong'});
      };
      final chunks = await runChat();
      final usage = chunks.singleWhere((c) => c.usage != null).usage!;
      expect(usage['total_cost'], 2.5);
      expect(usage['_cost_diag'], contains('HTTP 404'));
      expect(usage['_cost_diag'], contains('total_cost 2.5'));
    });

    test('L22-T-NO-ID-DIAG: без id и суммы — честная диагностика',
        () async {
      const sse = <String>[
        'data: {"choices":[{"delta":{"content":"Ответ"}}]}',
        'data: {"choices":[],"usage":{"prompt_tokens":10,'
            '"completion_tokens":5}}',
        'data: [DONE]',
      ];
      _responder = (req) => _StubResult(200, sse.join('\n'));
      final chunks = await runChat();
      final usage = chunks.singleWhere((c) => c.usage != null).usage!;
      expect(usage.containsKey('total_cost'), isFalse);
      final cost = MessageCost.fromUsage(usage);
      expect(cost!.cost, isNull);
      expect(cost.totalTokens, 15);
      expect(cost.diagnostic, contains('id генерации нет'));
    });
  });
}
