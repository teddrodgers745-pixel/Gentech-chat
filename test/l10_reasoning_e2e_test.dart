// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/widgets/message_view.dart';

typedef _RequestHandler = Future<void> Function(
  HttpRequest request,
  String rawBody,
);

class _CapturedRequest {
  final String path;
  final String? authorization;
  final Map<String, dynamic> body;

  const _CapturedRequest({
    required this.path,
    required this.authorization,
    required this.body,
  });
}

late HttpServer _server;
late _RequestHandler _handler;
final List<_CapturedRequest> _requests = <_CapturedRequest>[];

/// Локальный loopback-адрес для e2e. Heal L49: провайдер
/// определяется точным хостом, путь с routerai.ru RouterAI не
/// делает — loopback это custom-эндпоинт, и effort уходит ему
/// плоским reasoning_effort. Объектная форма RouterAI проверяется
/// reasoningPayloadForTest по настоящему адресу routerai.ru.
String _routerAiBase() => 'http://127.0.0.1:${_server.port}/routerai.ru';

Future<void> _replyJson(HttpRequest request, Map<String, dynamic> json) async {
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(json));
  await request.response.close();
}

Future<void> _replySse(HttpRequest request, List<String> lines) async {
  request.response.headers.contentType =
      ContentType('text', 'event-stream', charset: 'utf-8');
  for (final line in lines) {
    request.response.write(line);
  }
  await request.response.close();
}

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: child),
      ),
    );

void main() {
  setUp(() async {
    // flutter_test устанавливает HttpOverrides, отвечающий 400 на любой
    // сетевой запрос. Для локального HTTP-сервера нужен стандартный
    // HttpClient (виджет-тесты в этом файле в сеть не ходят).
    HttpOverrides.global = null;
    _requests.clear();
    _handler = (request, rawBody) async {
      await _replyJson(request, <String, dynamic>{
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'message': <String, dynamic>{'content': 'OK'},
            'finish_reason': 'stop',
          },
        ],
      });
    };
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      final raw = await utf8.decoder.bind(request).join();
      Map<String, dynamic> body = <String, dynamic>{};
      if (raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) body = Map<String, dynamic>.from(decoded);
      }
      _requests.add(_CapturedRequest(
        path: request.uri.path,
        authorization: request.headers.value('authorization'),
        body: body,
      ));
      await _handler(request, raw);
    });
  });

  tearDown(() async {
    await _server.close(force: true);
  });

  test('L10-REASON-T-LEVEL', () async {
    final selected = ChatService.resolveReasoningEffort(
      supported: true,
      levels: const <String>['low', 'high'],
      savedLevel: 'high',
      defaultEffort: 'low',
    );
    expect(selected, 'high');

    await ChatService().sendMessage(
      baseUrl: _routerAiBase(),
      apiKey: 'router-key-123',
      model: 'deepseek/deepseek-v4-flash',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'Привет'},
      ],
      stream: false,
      reasoningEffort: selected,
    ).toList();

    expect(_requests, hasLength(1));
    expect(_requests.single.authorization, 'Bearer router-key-123');
    expect(_requests.single.body['model'], 'deepseek/deepseek-v4-flash');
    // Loopback — custom-эндпоинт: effort плоским полем, без
    // маскировки под RouterAI по подстроке пути.
    expect(_requests.single.body['reasoning_effort'], 'high');
    expect(_requests.single.body.containsKey('reasoning'), isFalse);
    // Настоящий RouterAI получает объектную форму.
    expect(
      ChatService.reasoningPayloadForTest(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'deepseek/deepseek-v4-flash',
        reasoningEffort: 'high',
      ),
      <String, dynamic>{
        'reasoning': <String, dynamic>{'effort': 'high'},
      },
    );

    // low из каталога не подменяется другим уровнем.
    expect(
      ChatService.resolveReasoningEffort(
        supported: true,
        levels: const <String>['low', 'high'],
        savedLevel: 'low',
        defaultEffort: 'high',
      ),
      'low',
    );
    expect(
      ChatService.reasoningPayloadForTest(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'deepseek/deepseek-v4-flash',
        reasoningEffort: 'low',
      ),
      <String, dynamic>{
        'reasoning': <String, dynamic>{'effort': 'low'},
      },
    );

    // none сохраняется как none (не превращается в off).
    expect(
      ChatService.resolveReasoningEffort(
        supported: true,
        levels: const <String>['none', 'low', 'high'],
        savedLevel: 'none',
        defaultEffort: 'low',
      ),
      'none',
    );
    expect(
      ChatService.reasoningPayloadForTest(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'deepseek/deepseek-v4-flash',
        reasoningEffort: 'none',
      ),
      <String, dynamic>{
        'reasoning': <String, dynamic>{'effort': 'none'},
      },
    );
  });

  test('L10-REASON-T-SSE', () async {
    _handler = (request, rawBody) async {
      await _replySse(request, <String>[
        'data: {"choices":[{"delta":{"role":"assistant","reasoning":null}}]}\n\n',
        'data: {"choices":[{"delta":{"reasoning":"R1"}}]}\n\n',
        'data: {"choices":[{"delta":{"reasoning":"R2"}}],"usage":{"completion_tokens_details":{"reasoning_tokens":5}}}\n\n',
        'data: {"choices":[{"delta":{"content":"A"},"finish_reason":"stop"}]}\n\n',
        'data: [DONE]\n\n',
      ]);
    };

    final chunks = await ChatService().sendMessage(
      baseUrl: _routerAiBase(),
      apiKey: 'router-key-123',
      model: 'deepseek/deepseek-v4-flash',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'Привет'},
      ],
      reasoningEffort: 'high',
    ).toList();

    final reasoning = chunks.map((c) => c.reasoning).join();
    final content = chunks.map((c) => c.content).join();
    expect(reasoning, 'R1R2');
    expect(content, 'A');
    // Чанк с usage не добавил reasoning повторно.
    expect(chunks.where((c) => c.reasoning.isNotEmpty).length, 2);
  });

  testWidgets('L10-REASON-T-SSE-UI', (tester) async {
    final message = ChatMessage(
      id: 'sse-ui',
      role: 'assistant',
      content: 'A',
      reasoning: 'R1R2',
    );
    await tester.pumpWidget(_wrap(MessageView(message: message)));
    await tester.pump();
    // Секция reasoning ровно одна.
    expect(find.text('Размышления'), findsOneWidget);
    await tester.tap(find.text('Размышления'));
    await tester.pumpAndSettle();
    expect(find.text('R1R2'), findsOneWidget);
  });

  test('L10-REASON-T-ROUNDTRIP', () async {
    _handler = (request, rawBody) async {
      await _replyJson(request, <String, dynamic>{
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'message': <String, dynamic>{
              'content': 'Ответ',
              'reasoning': 'Рассуждение модели',
            },
            'finish_reason': 'stop',
          },
        ],
      });
    };

    final chunks = await ChatService().sendMessage(
      baseUrl: _routerAiBase(),
      apiKey: 'k',
      model: 'deepseek/deepseek-v4-flash',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'q'},
      ],
      stream: false,
      reasoningEffort: 'high',
    ).toList();

    final reasoning = chunks.map((c) => c.reasoning).join();
    final content = chunks.map((c) => c.content).join();
    expect(reasoning, 'Рассуждение модели');
    expect(content, 'Ответ');

    final original = ChatMessage(
      id: 'roundtrip',
      role: 'assistant',
      content: content,
      reasoning: reasoning,
    );
    final restored = ChatMessage.fromJson(
      Map<String, dynamic>.from(
        jsonDecode(jsonEncode(original.toJson())) as Map,
      ),
    );
    expect(restored.reasoning, original.reasoning);
    expect(restored.content, original.content);

    // Старая история без поля reasoning читается терпимо.
    final legacy = ChatMessage.fromJson(<String, dynamic>{
      'id': 'legacy',
      'role': 'assistant',
      'content': 'Старый ответ',
    });
    expect(legacy.reasoning, '');
  });

  testWidgets('L10-REASON-T-ROUNDTRIP-UI', (tester) async {
    final original = ChatMessage(
      id: 'rt-ui',
      role: 'assistant',
      content: 'Ответ',
      reasoning: 'Рассуждение модели',
    );
    final restored = ChatMessage.fromJson(
      Map<String, dynamic>.from(
        jsonDecode(jsonEncode(original.toJson())) as Map,
      ),
    );

    for (final m in <ChatMessage>[original, restored]) {
      await tester.pumpWidget(_wrap(MessageView(
        key: ValueKey<String>(m.id),
        message: m,
      )));
      await tester.pump();
      expect(find.text('Размышления'), findsOneWidget);
      await tester.tap(find.text('Размышления'));
      await tester.pumpAndSettle();
      expect(find.text('Рассуждение модели'), findsOneWidget);
      await tester.pumpWidget(_wrap(const SizedBox.shrink()));
      await tester.pump();
    }
  });

  test('L10-REASON-T-TOKENS', () async {
    _handler = (request, rawBody) async {
      await _replySse(request, <String>[
        'data: {"choices":[{"delta":{"content":"Ответ"}}]}\n\n',
        'data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"completion_tokens_details":{"reasoning_tokens":42}}}\n\n',
        'data: [DONE]\n\n',
      ]);
    };

    final chunks = await ChatService().sendMessage(
      baseUrl: _routerAiBase(),
      apiKey: 'k',
      model: 'deepseek/deepseek-v4-flash',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'q'},
      ],
    ).toList();

    expect(chunks.map((c) => c.reasoning).join(), isEmpty);
    expect(chunks.map((c) => c.content).join(), 'Ответ');
    final withUsage = chunks.where((c) => c.usage != null).toList();
    expect(withUsage, isNotEmpty);
    final details = withUsage.last.usage?['completion_tokens_details'];
    expect(details is Map ? details['reasoning_tokens'] : null, 42);
  });

  testWidgets('L10-REASON-T-TOKENS-UI', (tester) async {
    final message = ChatMessage(
      id: 'tokens-ui',
      role: 'assistant',
      content: 'Ответ',
    );
    await tester.pumpWidget(_wrap(MessageView(message: message)));
    await tester.pump();
    // Reasoning-токены без текста не создают секцию рассуждений.
    expect(find.text('Размышления'), findsNothing);
    expect(find.byType(RichMarkdown), findsOneWidget);
  });

  test('L10-REASON-T-NOLEVELS', () async {
    const connection = CatalogConnection(
      id: 'routerai-fixture',
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'fixture',
    );
    final entry = ProviderCatalogService.parseEntry(
      <String, dynamic>{
        'id': 'deepseek/deepseek-v4-flash',
        'type': 'chat',
        'supported_parameters': <String>[
          'include_reasoning',
          'reasoning',
          'reasoning_effort',
        ],
      },
      connection,
    );
    expect(entry, isNotNull);
    final e = entry;
    final levels = e.reasoning?.levels ?? const <String>[];
    expect(levels, isEmpty);

    final effort = ChatService.resolveReasoningEffort(
      supported: e.reasoning != null && levels.isNotEmpty,
      levels: levels,
      savedLevel: 'high',
    );
    expect(effort, isNull);

    await ChatService().sendMessage(
      baseUrl: _routerAiBase(),
      apiKey: 'k',
      model: 'deepseek/deepseek-v4-flash',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'q'},
      ],
      stream: false,
      reasoningEffort: effort,
    ).toList();

    expect(_requests.single.body.containsKey('reasoning'), isFalse);
    expect(_requests.single.body.containsKey('reasoning_effort'), isFalse);
    expect(
      ChatService.reasoningPayloadForTest(
        baseUrl: 'https://routerai.ru/api/v1',
        model: 'deepseek/deepseek-v4-flash',
        reasoningEffort: null,
      ),
      isEmpty,
    );
  });

  test('L16-REASON-ERGO: minimal/xhigh из каталога Polza уходят как есть',
      () {
    // amazon/ergo-1.0 на Polza: capabilities.reasoning_effort.values =
    // [minimal, low, medium, high, xhigh, max] (+ none у части
    // провайдеров). 'minimal' вне enum ReasoningLevel — раньше
    // chat_screen пропускал уровень через ReasoningMapper.fromId и
    // получал 'off', блок reasoning не отправлялся.
    const levels = <String>[
      'minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'none',
    ];
    for (final saved in <String>['minimal', 'xhigh']) {
      final effort = ChatService.resolveReasoningEffort(
        supported: true,
        levels: levels,
        savedLevel: saved,
      );
      expect(effort, saved);
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://polza.ai/api/v1',
          model: 'amazon/ergo-1.0',
          reasoningEffort: effort,
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': saved},
        },
      );
    }
  });
}
