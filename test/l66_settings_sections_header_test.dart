// Copyright (c) 2026 Minkail. All rights reserved.

// L66-settings-sections + header + composer:
//  - настройки разбиты на разделы хаба, ни одна существующая
//    настройка не потеряна: каждая проверяется в своём разделе;
//  - поиск по разделам фильтрует хаб по названиям настроек;
//  - подключения: карточки Polza/RouterAI с балансом и лимитом,
//    бюджет GenTech с балансом провайдера не смешан;
//  - вход в расходы (#1097) из раздела расходов;
//  - значения переключателей/палитры сохраняются как раньше;
//  - шапка: человеческое имя модели из каталога (#1094) и короткий
//    провайдер вместо технического id, длинное имя — ellipsis;
//  - поиск в композере не синий (тёплая медь), геометрия капсул на
//    320px цела, отправка внутри поля;
//  - светлая и тёмная темы хаба.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/catalog_entry.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/search/search_controller.dart';
import 'package:gentech_chat/screens/expenses_screen.dart';
import 'package:gentech_chat/screens/settings_screen.dart';
import 'package:gentech_chat/theme.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';
import 'package:gentech_chat/widgets/model_header_pill.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> openSection(WidgetTester tester, String name) async {
    final card = find.byKey(ValueKey<String>('settings_section_$name'));
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(card);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> backToHub(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.arrow_back).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('L66-T-HUB: хаб показывает все разделы, поиск фильтрует',
      (tester) async {
    await pumpSettings(tester);
    for (final name in const <String>[
      'connections',
      'models',
      'expenses',
      'appearance',
      'voice',
      'data',
      'tools',
      'about',
    ]) {
      final card = find.byKey(ValueKey<String>('settings_section_$name'));
      await tester.scrollUntilVisible(
        card,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(card, findsOneWidget, reason: 'раздел $name на хабе');
    }
    // Поиск по названию настройки внутри раздела.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey<String>('settings_search')),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('settings_search')),
      'валют',
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('settings_section_expenses')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_connections')),
      findsNothing,
    );
  });

  testWidgets('L66-T-SECTIONS: все существующие настройки в своих разделах',
      (tester) async {
    await pumpSettings(tester);

    await openSection(tester, 'connections');
    expect(find.byKey(const ValueKey<String>('polza_auth_card')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('routerai_auth_card')),
        findsOneWidget);
    expect(find.text('Баланс'), findsNWidgets(2));
    expect(find.text('Лимит'), findsNWidgets(2));
    expect(find.textContaining('разные суммы'), findsOneWidget,
        reason: 'баланс провайдера не смешан с бюджетом GenTech');
    await backToHub(tester);

    await openSection(tester, 'models');
    expect(find.text('Каталог моделей'), findsOneWidget);
    expect(find.text('Без пресета'), findsOneWidget);
    expect(find.text('Создать пресет'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'expenses');
    expect(find.text('Показывать стоимость ответов'), findsOneWidget);
    expect(find.text('Валюта'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'appearance');
    expect(find.text('Шрифт текста'), findsOneWidget);
    expect(find.text('Шрифт кода'), findsOneWidget);
    expect(find.textContaining('Размер текста:'), findsOneWidget);
    expect(find.textContaining('Межстрочный интервал:'), findsOneWidget);
    expect(find.text('Пример ответа'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'voice');
    expect(find.text('Автоозвучка ответов'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'data');
    expect(find.text('Экспорт пресетов'), findsOneWidget);
    expect(find.text('Импорт пресетов'), findsOneWidget);
    expect(find.textContaining('Keystore'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'tools');
    expect(find.text('Инструменты'), findsOneWidget);
    expect(find.text('Коннекторы'), findsOneWidget);
    await backToHub(tester);

    await openSection(tester, 'about');
    expect(find.text('GenTech Chat'), findsOneWidget);
    expect(find.textContaining('Версия'), findsOneWidget);
  });

  testWidgets('L66-T-EXPENSES-ENTRY: вход в расходы из раздела расходов',
      (tester) async {
    await pumpSettings(tester);
    await openSection(tester, 'expenses');
    final entry = find.byKey(
      const ValueKey<String>('settings_expenses_entry'),
    );
    await tester.ensureVisible(entry);
    await tester.pump();
    await tester.tap(entry);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ExpensesScreen), findsOneWidget);
  });

  testWidgets('L66-T-VALUES: значения сохраняются как раньше',
      (tester) async {
    final beforeCost = settings.showCost;
    final beforeTts = settings.autoTts;
    final beforePalette = settings.paletteId;
    addTearDown(() {
      settings.setShowCost(beforeCost);
      settings.setAutoTts(beforeTts);
      settings.setPalette(beforePalette);
    });
    await pumpSettings(tester);

    await openSection(tester, 'expenses');
    await tester.tap(find.text('Показывать стоимость ответов'));
    await tester.pump();
    expect(settings.showCost, isNot(beforeCost));
    await backToHub(tester);

    await openSection(tester, 'voice');
    await tester.tap(find.text('Автоозвучка ответов'));
    await tester.pump();
    expect(settings.autoTts, isNot(beforeTts));
    await backToHub(tester);

    await openSection(tester, 'appearance');
    await tester.tap(find.text('Тёмная'));
    await tester.pump();
    expect(settings.paletteId, 'dark');
    await tester.tap(find.text('Светлая'));
    await tester.pump();
    expect(settings.paletteId, 'light');
  });

  testWidgets('L66-T-THEMES: хаб в светлой и тёмной палитрах',
      (tester) async {
    final beforePalette = settings.paletteId;
    addTearDown(() => settings.setPalette(beforePalette));
    await pumpSettings(tester);

    Color hubCardColor() {
      final material = tester.widget<Material>(
        find.ancestor(
          of: find.byKey(
              const ValueKey<String>('settings_section_connections')),
          matching: find.byType(Material),
        ).first,
      );
      return material.color!;
    }

    settings.setPalette('light');
    await tester.pump();
    final light = hubCardColor();
    expect(light, palettes.firstWhere((x) => x.id == 'light').card);

    settings.setPalette('dark');
    await tester.pump();
    final dark = hubCardColor();
    expect(dark, palettes.firstWhere((x) => x.id == 'dark').card);
    expect(dark, isNot(light));
    expect(tester.takeException(), isNull);
  });

  test('L66-T-HEADER-LABEL: человеческое имя и короткий провайдер', () {
    final fromCatalog = modelHeaderLabel(
      modelId: 'openai/gpt-5.2-chat-latest',
      providerId: 'polza',
      entry: const CatalogEntry(
        id: 'openai/gpt-5.2-chat-latest',
        name: 'GPT 5.2 Chat',
      ),
    );
    expect(fromCatalog.name, 'GPT 5.2 Chat');
    expect(fromCatalog.provider, 'Polza');

    // Без записи каталога имя форматируется из id, не технический slug.
    final formatted = modelHeaderLabel(
      modelId: 'minimax/minimax-m4',
      providerId: 'routerai',
    );
    expect(formatted.name, 'MiniMax M4');
    expect(formatted.provider, 'RouterAI');

    final empty = modelHeaderLabel(modelId: ' ', providerId: 'polza');
    expect(empty.name, 'Быстрый доступ');
    expect(empty.provider, '');
  });

  testWidgets('L66-T-HEADER-PILL: имя из каталога в шапке, тап работает, '
      'длинное имя не ломает шапку на 320px', (tester) async {
    final beforeModel = settings.model;
    final beforeBaseUrl = settings.baseUrl;
    addTearDown(() {
      settings.model = beforeModel;
      settings.baseUrl = beforeBaseUrl;
    });
    settings.baseUrl = 'https://polza.ai/api/v1';
    settings.model = 'vendor/very-long-model-id-for-header-test';
    providerCatalog.debugSeedCache(
      'global',
      const <CatalogEntry>[
        CatalogEntry(
          id: 'vendor/very-long-model-id-for-header-test',
          name: 'Очень Длинное Человеческое Имя Модели Для Шапки Чата',
        ),
      ],
      DateTime(2026, 12, 30),
    );

    var taps = 0;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            toolbarHeight: 76,
            leading: const IconButton(
              icon: Icon(Icons.menu),
              onPressed: null,
            ),
            title: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Новый чат',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                ModelHeaderPill(onTap: () => taps++),
              ],
            ),
            actions: const [
              IconButton(icon: Icon(Icons.wb_sunny_outlined), onPressed: null),
              IconButton(
                  icon: Icon(Icons.add_comment_outlined), onPressed: null),
              IconButton(icon: Icon(Icons.tune_rounded), onPressed: null),
            ],
          ),
          body: const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.textContaining(
        'Очень Длинное Человеческое Имя Модели Для Шапки Чата',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Polza', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('very-long-model-id'), findsNothing,
        reason: 'технический id в шапке не показывается');
    final nameText = tester.widget<Text>(
      find.byKey(const ValueKey<String>('model_header_name')),
    );
    // L70: имя целиком через scaleDown, а не ellipsis с потерей модели.
    expect(nameText.overflow, isNull);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey<String>('model_header_name')),
        matching: find.byType(FittedBox),
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull,
        reason: 'длинное имя не переполняет шапку на 320px');

    await tester.tap(find.byKey(const ValueKey<String>('model_header_pill')));
    await tester.pump();
    expect(taps, 1, reason: 'тап открывает быстрый выбор как раньше');
  });

  testWidgets('L66-T-COMPOSER: поиск не синий, геометрия на 320px цела',
      (tester) async {
    final beforeMode = settings.searchMode;
    addTearDown(() {
      settings.searchMode = beforeMode;
      chatSearch.setEnabled(true);
    });
    settings.searchMode = 'native';
    chatSearch.setEnabled(true);

    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TextChatInput(
              capabilities: const ActiveModelCapabilities(
                kind: ActiveModelKind.text,
                modelId: 'test/model',
                normalizedId: 'test/model',
                reasoning: true,
                reasoningLevels: <String>[
                  'none',
                  'minimal',
                  'low',
                  'medium',
                  'high',
                  'xhigh',
                  'max',
                ],
                reasoningDefault: 'medium',
                supportsNativeSearch: true,
              ),
              controller: TextEditingController(),
              onSend: () {},
              onAttach: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final searchCapsule = find.byKey(
      const ValueKey<String>('composer_search_capsule'),
    );
    final container = tester.widget<AnimatedContainer>(
      find.descendant(
        of: searchCapsule,
        matching: find.byType(AnimatedContainer),
      ),
    );
    final decoration = container.decoration! as BoxDecoration;
    expect(decoration.color, isNot(const Color(0xFF3B82F6)),
        reason: 'поиск больше не синий');
    expect(decoration.color, const Color(0xFF4A3220),
        reason: 'включённый поиск — тёплая медь/графит');

    final send = tester.getRect(find.byIcon(Icons.send_rounded));
    final search = tester.getRect(searchCapsule);
    final reasoning = tester.getRect(
      find.byKey(const ValueKey<String>('composer_reasoning_capsule')),
    );
    expect(send.right, lessThanOrEqualTo(320),
        reason: 'отправка внутри поля на 320px');
    // Вечер 2026-12-31: на 320 капсулы целиком первым рядом,
    // скрепка и отправка вторым рядом справа — «Поиск» не «По…».
    expect(reasoning.right, lessThan(search.left));
    expect(search.bottom, lessThanOrEqualTo(send.top));
    expect(find.text('Встроенный поиск'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
