// Copyright (c) 2026 Minkail. All rights reserved.

// L65-unified-reasoning (решение Tedd): единый список уровней
// размышлений вместо тумблера вкл/выкл и «По умолчанию»/«Авто».
// - RouterAI без learned: список none..max целиком, default
//   medium уходит в запрос явно;
// - Polza: точный список каталога в его порядке, none только
//   если каталог дал;
// - ошибка RouterAI назвала уровни -> запомнить по
//   connectionId+providerId+modelId, повтор один раз ближайшим,
//   дальше список только настоящие уровни модели; сырой текст
//   не показывается; журнал: одна запись по usage повтора
//   (первый запрос бесплатная ошибка, usage не yielded);
// - none отклонён -> low, none уходит из списка модели;
// - выбор и learned переживают перезапуск.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/learned_reasoning.dart';
import 'package:gentech_chat/core/models/model_identity.dart';
import 'package:gentech_chat/services/chat_service.dart';

// ---------- перехват HTTP (как a2_11: http ходит через dart:io) ----------

class _StubReply {
  final int statusCode;
  final String body;
  const _StubReply(this.statusCode, this.body);
}

final List<Map<String, dynamic>> _bodies = <Map<String, dynamic>>[];
List<_StubReply> _replies = <_StubReply>[];

class _StubHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _StubHttpClient();
}

class _StubHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _StubRequest(method, url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  void removeAll(String name) => values.remove(name.toLowerCase());

  @override
  void remove(String name, Object value) {
    if (values[name.toLowerCase()] == value) {
      values.remove(name.toLowerCase());
    }
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    values.forEach((k, v) => action(k, <String>[v]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubRequest implements HttpClientRequest {
  final String _method;
  final Uri _uri;
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final BytesBuilder _buffer = BytesBuilder();

  _StubRequest(this._method, this._uri);

  @override
  HttpHeaders get headers => _headers;
  @override
  String get method => _method;
  @override
  Uri get uri => _uri;

  @override
  void add(List<int> data) => _buffer.add(data);

  @override
  void write(Object? obj) => _buffer.add(utf8.encode(obj.toString()));

  @override
  Future addStream(Stream<List<int>> stream) async {
    await for (final d in stream) {
      _buffer.add(d);
    }
  }

  @override
  Future<HttpClientResponse> close() async {
    final raw = utf8.decode(_buffer.takeBytes(), allowMalformed: true);
    if (raw.isNotEmpty) {
      _bodies.add(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    }
    final reply = _replies.isNotEmpty
        ? _replies.removeAt(0)
        : const _StubReply(500, 'no reply queued');
    return _StubResponse(reply.statusCode, utf8.encode(reply.body));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  final int statusCode;
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final List<int> _body;

  _StubResponse(this.statusCode, this._body);

  @override
  HttpHeaders get headers => _headers;
  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'Error';
  @override
  int get contentLength => _body.length;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => true;
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> data)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    final c = StreamController<List<int>>();
    c.add(_body);
    c.close();
    return c.stream.listen(onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError ?? false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

String _errorBody(String wanted) => jsonEncode(<String, dynamic>{
      'error': <String, dynamic>{
        'message': "reasoning_effort $wanted is not supported for this "
            "model, supported values: [<ReasoningEffort.low: 'low'>, "
            "<ReasoningEffort.high: 'high'>, "
            "<ReasoningEffort.max: 'max'>]",
        'code': 400,
      },
    });

String _okBody() => jsonEncode(<String, dynamic>{
      'choices': <Map<String, dynamic>>[
        <String, dynamic>{
          'message': <String, dynamic>{'content': 'OK'},
          'finish_reason': 'stop',
        },
      ],
      'usage': <String, dynamic>{
        'prompt_tokens': 10,
        'completion_tokens': 5,
        'total_tokens': 15,
        'cost': 0.42,
      },
    });

Future<List<StreamChunk>> _send(String model, String effort) {
  return ChatService()
      .sendMessage(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: model,
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'q'},
        ],
        stream: false,
        reasoningEffort: effort,
        searchEnabledOverride: false,
        searchModeOverride: 'off',
        webSearchSupportedOverride: false,
      )
      .toList();
}

String? _effortOf(Map<String, dynamic> body) {
  final r = body['reasoning'];
  if (r is Map) return r['effort']?.toString();
  return body['reasoning_effort']?.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HttpOverrides.global = _StubHttpOverrides();
  });
  tearDownAll(() {
    HttpOverrides.global = null;
  });
  setUp(() {
    _bodies.clear();
    _replies = <_StubReply>[];
    settings.learnedReasoningLevels.clear();
    ChatService.reasoningMandatoryProbe = null;
    ChatService.reasoningDefaultProbe = null;
  });

  group('L65-UNIFIED: список и дефолт', () {
    test('единый список по возрастанию, default medium явно', () {
      expect(unifiedReasoningLevels, <String>[
        'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
      ]);
      // Saved нет -> контроллер ставит medium, запрос несёт его явно.
      final resolved = ChatService.resolveReasoningEffort(
        supported: true,
        levels: unifiedReasoningLevels,
        savedLevel: null,
        defaultEffort: unifiedReasoningDefault,
      );
      expect(resolved, 'medium');
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'vendor/model',
          reasoningEffort: resolved,
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'medium'},
        },
      );
      // Старый сохранённый 'default' мигрирует на medium.
      expect(
        ChatService.resolveReasoningEffort(
          supported: true,
          levels: unifiedReasoningLevels,
          savedLevel: 'default',
          defaultEffort: unifiedReasoningDefault,
        ),
        'medium',
      );
    });

    test('Polza: точный список каталога в его порядке, none по каталогу',
        () {
      const catalog = <String>['minimal', 'low', 'medium', 'high', 'xhigh'];
      // Список не дополняется единым: none/max не появляются.
      expect(catalog, isNot(contains('none')));
      expect(
        ChatService.resolveReasoningEffort(
          supported: true,
          levels: catalog,
          savedLevel: 'xhigh',
          defaultEffort: 'medium',
        ),
        'xhigh',
      );
      // Выбор вне каталога -> дефолт каталога, не выдуманный уровень.
      expect(
        ChatService.resolveReasoningEffort(
          supported: true,
          levels: catalog,
          savedLevel: 'max',
          defaultEffort: 'medium',
        ),
        'medium',
      );
      const withNone = <String>['none', 'low', 'high'];
      expect(
        ChatService.resolveReasoningEffort(
          supported: true,
          levels: withNone,
          savedLevel: 'none',
          defaultEffort: 'low',
        ),
        'none',
      );
    });

    test('learned [low,high,max]: none->low, xhigh->max, списка none нет',
        () {
      const learned = <String>['low', 'high', 'max'];
      expect(nearestSupportedEffort('none', learned), 'low');
      expect(nearestSupportedEffort('xhigh', learned), 'max');
      expect(nearestSupportedEffort('medium', learned), 'high');
      expect(nearestSupportedEffort('default', learned), 'high');
      final ui = learnedReasoningUiLevels(learned);
      expect(ui, learned);
      expect(ui, isNot(contains('none')));
      expect(ui, isNot(contains('default')));
    });
  });

  group('L65-RETRY: ошибка учит, повтор ближайшим, журнал один раз', () {
    test('medium отклонён -> learned [low,high,max], повтор high',
        () async {
      _replies = <_StubReply>[
        _StubReply(400, _errorBody('medium')),
        _StubReply(200, _okBody()),
      ];
      final chunks = await _send('mistralai/mistral-5-flash-l65', 'medium');
      expect(_bodies, hasLength(2), reason: 'ровно один повтор');
      expect(_effortOf(_bodies[0]), 'medium');
      expect(_effortOf(_bodies[1]), 'high');
      // Learned запомнен по идентичности маршрута.
      expect(
        settings.learnedLevelsFor('https://routerai.ru/api/v1',
            'mistralai/mistral-5-flash-l65'),
        <String>['low', 'high', 'max'],
      );
      // Журнал: usage только от успешного повтора, один раз —
      // платная запись одна, ошибка записи не создаёт.
      final usages = chunks.where((c) => c.usage != null).toList();
      expect(usages, hasLength(1));
      expect(usages.single.usage!['cost'], 0.42);
      expect(chunks.map((c) => c.content).join(), contains('OK'));
    });

    test('none отклонён -> повтор low, none уходит из списка', () async {
      _replies = <_StubReply>[
        _StubReply(400, _errorBody('none')),
        _StubReply(200, _okBody()),
      ];
      await _send('google/gemini-l65', 'none');
      expect(_bodies, hasLength(2));
      expect(_effortOf(_bodies[0]), 'none');
      expect(_effortOf(_bodies[1]), 'low');
      final learned = settings.learnedLevelsFor(
          'https://routerai.ru/api/v1', 'google/gemini-l65');
      expect(learnedReasoningUiLevels(learned),
          <String>['low', 'high', 'max']);
    });

    test('learned уже есть: заведомо падающий запрос не шлётся', () async {
      settings.rememberReasoningLevels('https://routerai.ru/api/v1',
          'vendor/known-l65', const <String>['low', 'high', 'max']);
      _replies = <_StubReply>[_StubReply(200, _okBody())];
      await _send('vendor/known-l65', 'xhigh');
      expect(_bodies, hasLength(1));
      expect(_effortOf(_bodies.single), 'max');
    });

    test('learned обновляется, если провайдер назвал другой список',
        () {
      final s = AppSettings();
      s.rememberReasoningLevels('https://routerai.ru/api/v1', 'vendor/m',
          const <String>['low', 'high', 'max']);
      s.rememberReasoningLevels('https://routerai.ru/api/v1', 'vendor/m',
          const <String>['none', 'low', 'medium']);
      expect(
        s.learnedLevelsFor('https://routerai.ru/api/v1', 'vendor/m'),
        <String>['none', 'low', 'medium'],
      );
    });
  });

  group('L65-RESTART: выбор и learned переживают перезапуск', () {
    test('reasoningByModel + learnedReasoningLevels из хранилища',
        () async {
      const identity = ModelIdentity(
        connectionId: 'routerai',
        providerId: 'routerai',
        modelId: 'vendor/model-x',
      );
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reasoningByModel': jsonEncode(<String, String>{
          identity.key: 'xhigh',
        }),
        'learnedReasoningLevels': jsonEncode(<String, List<String>>{
          identity.key: <String>['low', 'high', 'max'],
        }),
      });
      final fresh = AppSettings();
      await fresh.load();
      expect(
        fresh.reasoningForModel('vendor/model-x', identity: identity),
        'xhigh',
      );
      expect(
        fresh.learnedLevelsFor('https://routerai.ru/api/v1', 'vendor/model-x',
            identity: identity),
        <String>['low', 'high', 'max'],
      );
      // Та же модель другого провайдера выбор не наследует.
      const polza = ModelIdentity(
        connectionId: 'polza',
        providerId: 'polza',
        modelId: 'vendor/model-x',
      );
      expect(fresh.reasoningForModel('vendor/model-x', identity: polza),
          isNull);
    });
  });
}
