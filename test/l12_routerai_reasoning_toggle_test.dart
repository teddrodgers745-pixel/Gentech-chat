// Copyright (c) 2026 Minkail. All rights reserved.

// L12-routerai-reasoning-toggle: тумблер мышления RouterAI medium/none.
//
// RouterAI не отдаёт уровни reasoning (специалист, 2026-12-18) —
// только 'reasoning' в supported_parameters. Тумблер: вкл -> effort
// medium, выкл -> effort none. Модель с уровнями каталога (Polza)
// не затронута, модель без reasoning тумблера не показывает.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/parsing/routerai_parser.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/models/reasoning_capability.dart';
import 'package:gentech_chat/services/chat_service.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

void main() {
  group('L12-TOGGLE-APPLIES', () {
    test('RouterAI + reasoning в supported_parameters, уровней нет', () {
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: const <String>['tools', 'reasoning'],
          hasCatalogLevels: false,
        ),
        isTrue,
      );
    });

    test('модель без reasoning тумблера не получает', () {
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: const <String>['tools', 'temperature'],
          hasCatalogLevels: false,
        ),
        isFalse,
      );
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: const <String>[],
          hasCatalogLevels: false,
        ),
        isFalse,
      );
    });

    test('модель с уровнями каталога не затронута (Polza)', () {
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: const <String>['reasoning'],
          hasCatalogLevels: true,
        ),
        isFalse,
      );
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: false,
          supportedParams: const <String>['reasoning'],
          hasCatalogLevels: false,
        ),
        isFalse,
      );
    });

    test('вкл по умолчанию, none — выкл', () {
      expect(ReasoningToggle.isOn(null), isTrue);
      expect(ReasoningToggle.isOn(''), isTrue);
      expect(ReasoningToggle.isOn('medium'), isTrue);
      expect(ReasoningToggle.isOn('none'), isFalse);
      expect(ReasoningToggle.effortForSaved(null), 'medium');
      expect(ReasoningToggle.effortForSaved('none'), 'none');
      expect(ReasoningToggle.effortFor(true), 'medium');
      expect(ReasoningToggle.effortFor(false), 'none');
    });
  });

  group('L12-TOGGLE-CATALOG', () {
    test('запись RouterAI: supportedParams переживают разбор', () {
      final entry = RouterAiParser.parseEntry(
        <String, dynamic>{
          'id': 'deepseek/deepseek-v4-flash',
          'architecture': <String, dynamic>{
            'input_modalities': <String>['text'],
            'output_modalities': <String>['text'],
          },
          'supported_parameters': <String>[
            'include_reasoning',
            'reasoning',
            'tools',
          ],
        },
        'routerai',
      );
      expect(entry, isNotNull);
      final e = entry!;
      expect(e.supportedParams, contains('reasoning'));
      expect(e.reasoning?.levels ?? const <String>[], isEmpty);
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: e.supportedParams,
          hasCatalogLevels: (e.reasoning?.levels ?? const <String>[])
              .isNotEmpty,
        ),
        isTrue,
      );
    });

    test('общий парсер тоже сохраняет supportedParams', () {
      const connection = CatalogConnection(
        id: 'routerai-fixture',
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'fixture',
      );
      final entry = ProviderCatalogService.parseEntry(
        <String, dynamic>{
          'id': 'deepseek/deepseek-v4-flash',
          'type': 'chat',
          'supported_parameters': <String>['reasoning'],
        },
        connection,
      );
      expect(entry.supportedParams, contains('reasoning'));
    });

    test('модель с уровнями: тумблер не применяется', () {
      final entry = RouterAiParser.parseEntry(
        <String, dynamic>{
          'id': 'vendor/model',
          'supported_parameters': <String>['reasoning'],
          'reasoning': <String, dynamic>{
            'supported_efforts': <String>['none', 'low', 'high'],
            'default_effort': 'low',
          },
        },
        'routerai',
      );
      expect(entry, isNotNull);
      expect(entry!.reasoning!.levels, <String>['none', 'low', 'high']);
      expect(
        ReasoningToggle.appliesTo(
          isRouterAi: true,
          supportedParams: entry.supportedParams,
          hasCatalogLevels: entry.reasoning!.levels.isNotEmpty,
        ),
        isFalse,
      );
    });
  });

  group('L12-TOGGLE-PAYLOAD', () {
    setUp(() {
      ChatService.reasoningMandatoryProbe = null;
      ChatService.reasoningDefaultProbe = null;
    });

    test('вкл даёт medium, выкл даёт none в payload RouterAI', () {
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'deepseek/deepseek-v4-flash',
          reasoningEffort: ReasoningToggle.effortForSaved('medium'),
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'medium'},
        },
      );
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'deepseek/deepseek-v4-flash',
          reasoningEffort: ReasoningToggle.effortForSaved('none'),
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'none'},
        },
      );
    });

    test('уровень каталога Polza уходит как есть', () {
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://polza.ai/api/v1',
          model: 'vendor/model',
          reasoningEffort: 'high',
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'high'},
        },
      );
    });

    test('e2e: тело запроса несёт effort тумблера (loopback — custom)', () async {
      HttpOverrides.global = null;
      final bodies = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final raw = await utf8.decoder.bind(request).join();
        bodies.add(Map<String, dynamic>.from(jsonDecode(raw) as Map));
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': 'OK'},
              'finish_reason': 'stop',
            },
          ],
        }));
        await request.response.close();
      });
      try {
        for (final saved in <String>['medium', 'none']) {
          await ChatService().sendMessage(
            baseUrl: 'http://127.0.0.1:${server.port}/routerai.ru',
            apiKey: 'fixture',
            model: 'deepseek/deepseek-v4-flash',
            messages: <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': 'q'},
            ],
            stream: false,
            reasoningEffort: ReasoningToggle.effortForSaved(saved),
          ).toList();
        }
      } finally {
        await server.close(force: true);
      }
      expect(bodies, hasLength(2));
      // Heal L49: loopback с routerai.ru в пути — custom-эндпоинт
      // (провайдер по точному хосту), а не RouterAI. Вкл уходит
      // плоским reasoning_effort; none custom-эндпоинту не
      // выдумывается. Объектная форма medium/none настоящего
      // RouterAI проверена тестом выше по https://routerai.ru.
      expect(bodies[0]['reasoning_effort'], 'medium');
      expect(bodies[0].containsKey('reasoning'), isFalse);
      expect(bodies[1].containsKey('reasoning'), isFalse);
      expect(bodies[1].containsKey('reasoning_effort'), isFalse);
    });
  });

  group('L12-TOGGLE-UI', () {
    Widget wrap(ActiveModelCapabilities caps) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: TextChatInput(capabilities: caps),
            ),
          ),
        );

    const toggleCaps = ActiveModelCapabilities(
      modelId: 'deepseek/deepseek-v4-flash',
      normalizedId: 'deepseek/deepseek-v4-flash',
      kind: ActiveModelKind.text,
      reasoning: true,
      reasoningToggle: true,
    );

    // L64 (Tedd, 2026-12-30): включённый тумблер подписан Medium —
    // в запрос реально уходит effort medium. «По умолчанию» здесь
    // нет: это подпись learned-уровней, где параметр опускается.
    testWidgets('капсула Medium, тап выключает и сохраняет none',
        (tester) async {
      settings.reasoningLevel = 'medium';
      await tester.pumpWidget(wrap(toggleCaps));
      await tester.pump();
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('Вкл'), findsNothing);
      expect(find.text('По умолчанию'), findsNothing);
      expect(find.text('Выкл'), findsNothing);

      await tester.tap(find.text('Medium'));
      await tester.pump();
      expect(settings.reasoningLevel, 'none');
      expect(find.text('Выкл'), findsOneWidget);
      expect(find.text('Medium'), findsNothing);

      await tester.tap(find.text('Выкл'));
      await tester.pump();
      expect(settings.reasoningLevel, 'medium');
      expect(find.text('Medium'), findsOneWidget);
    });

    testWidgets('модель без reasoning: тумблера нет', (tester) async {
      settings.reasoningLevel = '';
      const caps = ActiveModelCapabilities(
        modelId: 'vendor/plain',
        normalizedId: 'vendor/plain',
        kind: ActiveModelKind.text,
      );
      await tester.pumpWidget(wrap(caps));
      await tester.pump();
      expect(find.text('Вкл'), findsNothing);
      expect(find.text('Medium'), findsNothing);
      expect(find.text('Выкл'), findsNothing);
      expect(find.text('Мышление'), findsOneWidget);
    });

    testWidgets('модель с уровнями: чипсы уровней, не тумблер',
        (tester) async {
      settings.reasoningLevel = 'medium';
      const caps = ActiveModelCapabilities(
        modelId: 'vendor/model',
        normalizedId: 'vendor/model',
        kind: ActiveModelKind.text,
        reasoning: true,
        reasoningLevels: <String>['none', 'medium', 'high'],
        reasoningDefault: 'medium',
      );
      await tester.pumpWidget(wrap(caps));
      await tester.pump();
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('Вкл'), findsNothing);
      expect(find.text('Выкл'), findsNothing);
    });
  });
}
