// Copyright (c) 2026 Minkail. All rights reserved.

// L67-first-launch: первый запуск (онбординг + главная).
//  - нет подключения и настройка не пройдена -> онбординг;
//    есть подключение (OAuth/ручное/пресет) -> онбординга нет;
//  - шаги: знакомство -> выбор Polza (рекомендуемая) / RouterAI ->
//    подключение существующим OAuth (фейк) -> готовность с
//    рекомендуемой моделью из каталога человеческим именем;
//  - пропуск «Позже» честный, ручной ключ — тихий отдельный путь;
//  - четыре равных действия главной ведут в существующие
//    инструменты/чат; отправка без подключения ведёт к подключению,
//    текст сохраняется, фейкового ответа нет;
//  - существующий пользователь ничего не теряет;
//  - онбординг тёмный графит/медь, светлая тема главной цела.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/catalog_entry.dart';
import 'package:gentech_chat/core/security/secure_secret_store.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/features/onboarding/onboarding_state.dart';
import 'package:gentech_chat/screens/chat_screen.dart';
import 'package:gentech_chat/screens/onboarding_screen.dart';
import 'package:gentech_chat/theme.dart';
import 'package:gentech_chat/widgets/home_actions.dart';

/// Фейковый Keystore (как в L49): без него load/persist настроек
/// ходят в платформенный канал Keystore, которого в тестах нет.
class _FakeSecretBackend implements SecretBackend {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<bool> write(String name, String value) async {
    values[name] = value;
    return true;
  }

  @override
  Future<bool> delete(String name) async {
    values.remove(name);
    return true;
  }
}

void _resetGlobals() {
  store.chats.clear();
  store.current = null;
  settings.apiKey = '';
  settings.baseUrl = '';
  settings.model = '';
  settings.paletteId = 'light';
  settings.onboardingDone = false;
  settings.documentContentType = 'presentation';
  selectedChatTool.value = null;
}

Future<void> _pumpChat(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    KeyedSubtree(
      key: UniqueKey(),
      child: MaterialApp(
        theme: buildTheme(settings.palette),
        home: const ChatScreen(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    secureSecrets.debugSetBackend(_FakeSecretBackend());
    secureSecrets.debugClearMemory();
    _resetGlobals();
  });
  tearDown(_resetGlobals);

  test('L67-T-GATE: онбординг только без подключения и без флага', () {
    bool has({
      bool polza = false,
      bool router = false,
      String url = '',
      String key = '',
      List<({String baseUrl, String apiKey})> presets =
          const <({String baseUrl, String apiKey})>[],
    }) =>
        hasAnyConnection(
          polzaAuthenticated: polza,
          routerAiAuthenticated: router,
          settingsBaseUrl: url,
          settingsApiKey: key,
          presets: presets,
        );

    // Нет ничего -> онбординг.
    expect(has(), isFalse);
    expect(
      shouldShowOnboarding(hasConnection: has(), onboardingDone: false),
      isTrue,
    );
    // Пропустил «Позже» -> больше не показываем.
    expect(
      shouldShowOnboarding(hasConnection: has(), onboardingDone: true),
      isFalse,
    );
    // Любой источник подключения -> онбординга нет.
    for (final connected in <bool>[
      has(polza: true),
      has(router: true),
      has(url: 'https://polza.ai/api/v1', key: 'pza_x'),
      has(url: 'https://example.com/v1', key: 'sk-x'),
      has(presets: const <({String baseUrl, String apiKey})>[
        (baseUrl: 'https://routerai.ru/api/v1', apiKey: 'sk-x'),
      ]),
    ]) {
      expect(connected, isTrue);
      expect(
        shouldShowOnboarding(
          hasConnection: connected,
          onboardingDone: false,
        ),
        isFalse,
      );
    }
    // Половина подключения подключением не считается.
    expect(has(url: 'https://polza.ai/api/v1'), isFalse);
    expect(has(key: 'pza_x'), isFalse);
    expect(
      has(presets: const <({String baseUrl, String apiKey})>[
        (baseUrl: '', apiKey: 'sk-x'),
      ]),
      isFalse,
    );
  });

  test('L67-T-RECOMMENDED: рекомендуемая модель только из каталога', () {
    final entries = <CatalogEntry>[
      const CatalogEntry(
        id: 'openai/text-embedding-3',
        type: 'embedding',
        modalities: <String>['text'],
      ),
      const CatalogEntry(
        id: 'deepseek/deepseek-chat',
        type: 'chat',
        modalities: <String>['text'],
        supportedParams: <String>['tools'],
        priceIn: 10,
        currency: 'RUB',
      ),
    ];
    expect(recommendedCatalogEntry(entries)?.id, 'deepseek/deepseek-chat');
    expect(
      recommendedModelHumanName(
        entries: entries,
        currentModelId: 'deepseek/deepseek-chat',
      ),
      'DeepSeek Chat',
    );
    // Каталог пуст — честно текущая модель, а не выдуманная запись.
    expect(
      recommendedModelHumanName(
        entries: const <CatalogEntry>[],
        currentModelId: 'qwen/qwen3-max',
      ),
      'Qwen3 Max',
    );
    expect(
      recommendedModelHumanName(
        entries: const <CatalogEntry>[],
        currentModelId: '',
      ),
      '',
    );
  });

  // Heal3 (#1107): plain-тест существующего пользователя идёт ДО
  // виджет-тестов чата. Он await-ит settings.load/markOnboardingDone,
  // а очередь _persist — общий синглтон: fire-and-forget сохранения
  // из fake-async зоны testWidgets (сеттеры настроек в ChatScreen)
  // оставляют хвост очереди в мёртвой зоне, и plain-тест после них
  // висит до 30-секундного таймаута, хотя прод-код исправен.
  // Проверки не ослаблены: подключение есть -> онбординга нет,
  // флаг пишется, настройки и ключ не сбрасываются.
  test('L67-T-EXISTING-USER: подключение есть — ничего не теряется',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'paletteId': 'dark',
      'model': 'qwen/qwen3-max',
      'baseUrl': 'https://polza.ai/api/v1',
    });
    await settings.load();
    settings.apiKey = 'pza_existing';
    expect(liveHasConnection(), isTrue);
    expect(
      shouldShowOnboarding(
        hasConnection: liveHasConnection(),
        onboardingDone: settings.onboardingDone,
      ),
      isFalse,
    );
    await settings.markOnboardingDone();
    expect(settings.onboardingDone, isTrue);
    expect(settings.paletteId, 'dark');
    expect(settings.model, 'qwen/qwen3-max');
    expect(settings.baseUrl, 'https://polza.ai/api/v1');
    expect(settings.apiKey, 'pza_existing');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('onboardingDone'), isTrue);
    expect(prefs.getString('model'), 'qwen/qwen3-max');
    expect(prefs.getString('paletteId'), 'dark');
    // Ключ в plain SharedPreferences не пишется (#1059).
    expect(prefs.getString('apiKey'), isNull);
  });

  testWidgets('L67-T-FLOW: шаги онбординга, фейковый OAuth, готовность',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final connected = ValueNotifier<bool>(false);
    OnboardingProvider? connectedVia;
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingScreen(
          onFinished: () => finished = true,
          onSkipped: () {},
          connectedOverride: connected,
          catalogEntriesOverride: const <CatalogEntry>[
            CatalogEntry(
              id: 'deepseek/deepseek-chat',
              type: 'chat',
              modalities: <String>['text'],
              supportedParams: <String>['tools'],
              priceIn: 10,
              currency: 'RUB',
            ),
          ],
          currentModelOverride: 'deepseek/deepseek-chat',
          connectOverride: (provider) async {
            connectedVia = provider;
            connected.value = true;
          },
        ),
      ),
    );
    await tester.pump();

    // Шаг 1: что такое GenTech, одна строка про цену и ключ,
    // тёмный графит даже при светлой теме приложения.
    expect(find.text('GenTech Chat'), findsOneWidget);
    expect(find.text('Настоящие модели, с именами'), findsOneWidget);
    expect(find.text('Видимая цена'), findsOneWidget);
    expect(
      find.text('Документы, которые можно править'),
      findsOneWidget,
    );
    expect(
      find.text(
        'Цена видна под ответом, а ключ хранится только на телефоне.',
      ),
      findsOneWidget,
    );
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, const Color(0xFF1B1A19));
    // На пути новичка нет технических слов и обещаний подписки.
    for (final forbidden in <String>[
      'Base URL',
      'API',
      'токен',
      'подписк',
      'пробн',
    ]) {
      expect(
        find.textContaining(forbidden),
        findsNothing,
        reason: forbidden,
      );
    }

    // Шаг 2: Polza рекомендуемая первой, RouterAI равноправная.
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_primary')),
    );
    await tester.pump();
    expect(find.text('Где живут модели'), findsOneWidget);
    expect(find.text('Рекомендуем'), findsOneWidget);
    expect(find.text('Polza AI'), findsOneWidget);
    expect(find.text('RouterAI'), findsOneWidget);
    final polzaY = tester
        .getTopLeft(
          find.byKey(const ValueKey<String>('onboarding_provider_polza')),
        )
        .dy;
    final routerY = tester
        .getTopLeft(
          find.byKey(
            const ValueKey<String>('onboarding_provider_routerAi'),
          ),
        )
        .dy;
    expect(polzaY, lessThan(routerY), reason: 'Polza первой');

    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_provider_routerAi')),
    );
    await tester.pump();
    expect(find.text('Выбрать RouterAI'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_primary')),
    );
    await tester.pump();

    // Шаг 3: подключение в браузере, ручной ключ тихим путём рядом.
    expect(find.text('Подключение RouterAI'), findsOneWidget);
    expect(find.text('У меня уже есть ключ'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_primary')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(connectedVia, OnboardingProvider.routerAi);

    // Шаг 4: готовность, рекомендуемая модель человеческим именем.
    expect(find.text('Готово'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('onboarding_ready_model')),
      findsOneWidget,
    );
    expect(find.text('DeepSeek Chat'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_primary')),
    );
    await tester.pump();
    expect(finished, isTrue);
  });

  testWidgets('L67-T-SKIP-AND-KEY: пропуск и ручной ключ', (tester) async {
    var skipped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingScreen(
          onFinished: () {},
          onSkipped: () => skipped = true,
          connectedOverride: ValueNotifier<bool>(false),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_skip')),
    );
    await tester.pump();
    expect(skipped, isTrue);

    // Ручной ключ: тихий путь тем же механизмом агрегатора (фейк).
    final connected = ValueNotifier<bool>(false);
    String? manualKey;
    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingScreen(
          key: UniqueKey(),
          initialStep: 1,
          onFinished: () {},
          onSkipped: () {},
          connectedOverride: connected,
          currentModelOverride: 'deepseek/deepseek-chat',
          manualKeyOverride: (provider, key) async {
            manualKey = key;
            connected.value = true;
            return true;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_primary')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_manual_key')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('onboarding_manual_key_field')),
      'pza_test_key',
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_manual_key_submit')),
    );
    await tester.pumpAndSettle();
    expect(manualKey, 'pza_test_key');
    expect(find.text('Готово'), findsOneWidget);
  });

  testWidgets('L67-T-HOME-ACTIONS: четыре равных действия, светлая тема',
      (tester) async {
    final light = palettes.firstWhere((p) => p.id == 'light');
    final tapped = <HomeAction>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(light),
        home: Scaffold(
          backgroundColor: light.bg,
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: HomeActions(palette: light, onAction: tapped.add),
          ),
        ),
      ),
    );
    await tester.pump();
    for (final action in HomeAction.values) {
      expect(find.text(action.title), findsOneWidget, reason: action.name);
    }
    final widths = <double>[
      for (final action in HomeAction.values)
        tester
            .getSize(
              find.byKey(ValueKey<String>('home_action_${action.name}')),
            )
            .width,
    ];
    for (final width in widths) {
      expect(width, closeTo(widths.first, 1), reason: 'действия равные');
    }
    for (final action in HomeAction.values) {
      await tester.tap(
        find.byKey(ValueKey<String>('home_action_${action.name}')),
      );
      await tester.pump();
    }
    expect(tapped, HomeAction.values);
    // Каждое действие — существующий инструмент или обычный чат.
    expect(HomeAction.research.chatToolId, 'deep_research');
    expect(HomeAction.documentReview.chatToolId, 'document_review');
    expect(HomeAction.createPdf.chatToolId, 'create_document');
    expect(HomeAction.writeText.chatToolId, isNull);
    for (final action in HomeAction.values) {
      final toolId = action.chatToolId;
      if (toolId != null) {
        expect(
          kChatTools.any((tool) => tool.id == toolId),
          isTrue,
          reason: toolId,
        );
      }
    }
  });

  testWidgets('L67-T-CHAT-HOME: действия главной включают инструменты',
      (tester) async {
    await _pumpChat(tester);
    expect(find.text('Что делаем?'), findsOneWidget);
    for (final action in HomeAction.values) {
      expect(find.text(action.title), findsOneWidget, reason: action.name);
    }
    // Без подключения на главной честная кнопка подключения.
    expect(
      find.byKey(const ValueKey<String>('home_connect_button')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('home_action_research')),
    );
    await tester.pump();
    expect(selectedChatTool.value?.id, 'deep_research');

    await tester.tap(
      find.byKey(const ValueKey<String>('home_action_createPdf')),
    );
    await tester.pump();
    expect(selectedChatTool.value?.id, 'create_document');
    expect(settings.documentContentType, 'document',
        reason: 'тип «Документ» — главный формат PDF');

    await tester.tap(
      find.byKey(const ValueKey<String>('home_action_writeText')),
    );
    await tester.pump();
    expect(selectedChatTool.value, isNull, reason: 'обычный чат');
  });

  testWidgets(
      'L67-T-SEND-NO-CONNECTION: отправка ведёт к подключению, '
      'текст цел, ответа нет', (tester) async {
    await _pumpChat(tester);
    final field = find.byType(EditableText).first;
    await tester.enterText(field, 'Привет, проверочный вопрос');
    await tester.pump();
    await tester.tap(find.byTooltip('Отправить'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Открылся шаг выбора агрегатора, фейкового ответа нет.
    expect(find.text('Где живут модели'), findsOneWidget);
    expect(store.current?.messages ?? const <Object>[], isEmpty);

    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding_skip')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Что делаем?'), findsOneWidget);
    final editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    expect(editable.controller.text, 'Привет, проверочный вопрос');
  });

  test('L67-T-SOURCE: мёртвый quick_setup не оживлён, OAuth существующий',
      () {
    final onboarding =
        File('lib/screens/onboarding_screen.dart').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    final chat = File('lib/screens/chat_screen.dart').readAsStringSync();
    for (final src in <String>[onboarding, main, chat]) {
      // Упоминание в комментарии допустимо, импорт/использование — нет.
      expect(src.contains("quick_setup_screen.dart';"), isFalse);
      expect(src.contains('QuickSetupScreen('), isFalse);
    }
    // Подключение — существующий OAuth PKCE обоих агрегаторов и
    // существующий ручной ключ, а не параллельный механизм.
    expect(onboarding.contains('polzaAuth.startOAuthPkceFlow'), isTrue);
    expect(onboarding.contains('routerAiAuth.startOAuthPkceFlow'), isTrue);
    expect(onboarding.contains('completeWithCodeOrKey'), isTrue);
    expect(main.contains('shouldShowOnboarding'), isTrue);
    expect(chat.contains('_openConnect'), isTrue);
  });
}
