// Copyright (c) 2026 Minkail. All rights reserved.

// L12 + L65-unified-reasoning: единый список уровней RouterAI.
//
// RouterAI не отдаёт уровни reasoning — только 'reasoning' в
// supported_parameters. L65: вместо тумблера вкл/выкл единый
// список none..max, по умолчанию medium явно. Модель с уровнями
// каталога (Polza) не затронута, модель без reasoning уровней
// не показывает.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/parsing/routerai_parser.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/models/learned_reasoning.dart';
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

    test('модель без reasoning единого списка не получает', () {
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

    test('единый список none..max, по умолчанию medium', () {
      expect(unifiedReasoningLevels, <String>[
        'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
      ]);
      expect(unifiedReasoningDefault, 'medium');
      expect(ReasoningToggle.onEffort, 'medium');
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

    test('модель с уровнями: единый список не применяется', () {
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

    test('medium и none уходят явно в payload RouterAI', () {
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'deepseek/deepseek-v4-flash',
          reasoningEffort: 'medium',
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'medium'},
        },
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

    test('e2e: тело запроса несёт effort уровня (loopback — custom)', () async {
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
            reasoningEffort: saved,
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
      reasoningLevels: unifiedReasoningLevels,
      reasoningDefault: unifiedReasoningDefault,
    );

    // L65: капсула всегда конкретный уровень; сохранённого выбора
    // нет в контроллере — medium. Тап циклит по единому списку,
    // «Выкл»/«По умолчанию» не существует.
    testWidgets('капсула Medium, тап даёт High по единому списку',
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
      expect(settings.reasoningLevel, 'high');
      expect(find.text('High'), findsOneWidget);
      expect(find.text('Выкл'), findsNothing);
    });

    testWidgets('модель без reasoning: уровней нет', (tester) async {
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

    testWidgets('модель с уровнями: капсула уровня каталога',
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
