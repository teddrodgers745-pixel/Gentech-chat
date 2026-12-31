// Copyright (c) 2026 Minkail. All rights reserved.

// Каталог моделей: человеческие имена, поиск по имени и id, фильтры
// только по подтверждённым фактам (неизвестное — «нет данных»),
// избранное/недавние после перезапуска, одна модель у двух провайдеров,
// офлайн-кэш с датой, embeddings не в основном списке.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/core/catalog/catalog_entry.dart';
import 'package:gentech_chat/core/catalog/model_catalog_browse.dart';
import 'package:gentech_chat/core/catalog/model_catalog_store.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/core/models/model_identity.dart';
import 'package:gentech_chat/screens/model_catalog_screen.dart';

CatalogEntry _entry(
  String id, {
  String name = '',
  String type = 'chat',
  List<String> modalities = const <String>['text'],
  List<String> supportedParams = const <String>['temperature'],
  bool? supportsTools,
  double? priceIn,
  double? priceOut,
  String currency = 'RUB',
  int? contextLength,
  CatalogReasoning? reasoning,
  bool reasoningUnknown = false,
}) {
  return CatalogEntry(
    id: id,
    name: name,
    type: type,
    rawType: type,
    typeSource:
        type.isEmpty ? CatalogTypeSources.unknown : CatalogTypeSources.catalog,
    modalities: modalities,
    supportedParams: supportedParams,
    supportsTools: supportsTools,
    priceIn: priceIn,
    priceOut: priceOut,
    currency: currency,
    contextLength: contextLength,
    reasoning: reasoning,
    reasoningUnknown: reasoningUnknown,
    capabilitiesSource: CatalogSources.connection,
    priceSource: (priceIn != null || priceOut != null)
        ? CatalogSources.connection
        : null,
  );
}

CatalogBrowseItem _item(
  CatalogEntry entry, {
  String connectionId = 'polza',
  String providerId = 'polza',
  String providerLabel = 'Polza AI',
  DateTime? syncedAt,
}) {
  return CatalogBrowseItem(
    entry: entry,
    identity: ModelIdentity(
      connectionId: connectionId,
      providerId: providerId,
      modelId: entry.id,
    ),
    providerLabel: providerLabel,
    baseUrl: 'https://example.invalid/v1',
    apiKey: 'test-key',
    syncedAt: syncedAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('человеческие имена', () {
    test('примеры из задания и соседние id', () {
      expect(formatModelId('minimax/minimax-m4'), 'MiniMax M4');
      expect(formatModelId('GigaChat-3-Pro'), 'GigaChat 3 Pro');
      expect(formatModelId('deepseek/deepseek-v3.2'), 'DeepSeek V3.2');
      expect(formatModelId('qwen/qwen3-max'), 'Qwen3 Max');
      expect(formatModelId('openai/gpt-5.2'), 'GPT 5.2');
      expect(formatModelId('meta-llama/llama-3.1-70b-instruct'),
          'Llama 3.1 70B Instruct');
      expect(formatModelId('models/gemini-2.5-flash'), 'Gemini 2.5 Flash');
    });

    test('значимое имя каталога побеждает, slug-имя форматируется', () {
      expect(
        humanModelName(_entry('vendor/x1', name: 'Модель Икс')),
        'Модель Икс',
      );
      expect(
        humanModelName(_entry('vendor/x1', name: 'Kimi K2')),
        'Kimi K2',
      );
      expect(
        humanModelName(_entry('vendor/x1', name: 'kimi-k2')),
        'Kimi K2',
      );
      expect(humanModelName(_entry('minimax/minimax-m4')), 'MiniMax M4');
    });

    test('небезопасный id показывается как есть, точный id не меняется', () {
      const weird = 'vendor/model@provider=fast';
      expect(formatModelId(weird), weird);
      const hash = 'vendor/0123456789abcdef0123456789abcdef';
      expect(formatModelId(hash), hash);
      final item = _item(_entry('minimax/minimax-m4'));
      expect(item.humanName, 'MiniMax M4');
      expect(item.modelId, 'minimax/minimax-m4');
    });
  });

  group('поиск и фильтры', () {
    final minimax = _item(_entry(
      'minimax/minimax-m4',
      modalities: const <String>['text', 'image'],
      supportedParams: const <String>['tools', 'web_search', 'reasoning'],
      supportsTools: true,
      priceIn: 10,
      priceOut: 40,
      contextLength: 200000,
    ));
    final plain = _item(_entry('vendor/plain-1', priceIn: 1, priceOut: 2));
    final unknown = _item(_entry(
      'vendor/mystery-1',
      type: '',
      modalities: const <String>[],
      supportedParams: const <String>[],
      reasoningUnknown: true,
    ));

    test('поиск по человеческому имени и по техническому id', () {
      expect(matchesCatalogQuery(minimax, 'MiniMax M4'), isTrue);
      expect(matchesCatalogQuery(minimax, 'minimax-m4'), isTrue);
      expect(matchesCatalogQuery(minimax, 'minimax/minimax-m4'), isTrue);
      expect(matchesCatalogQuery(minimax, 'gigachat'), isFalse);
    });

    test('фильтры оставляют только подтверждённое каталогом', () {
      const imageFilter = CatalogBrowseFilter(imageInputOnly: true);
      expect(imageFilter.accepts(minimax), isTrue);
      // modalities заявлены без image — заявленное отсутствие.
      expect(imageFilter.accepts(plain), isFalse);
      expect(modelFacts(plain.entry).imageInput, isFalse);
      // modalities нет — «нет данных», фильтр тоже отсекает, но факт null.
      expect(imageFilter.accepts(unknown), isFalse);
      expect(modelFacts(unknown.entry).imageInput, isNull);
      expect(modelFacts(unknown.entry).tools, isNull);
      expect(modelFacts(unknown.entry).search, isNull);
      expect(modelFacts(unknown.entry).reasoning, isNull);
      expect(modelFacts(unknown.entry).category, isNull);

      expect(const CatalogBrowseFilter(toolsOnly: true).accepts(minimax),
          isTrue);
      expect(const CatalogBrowseFilter(searchOnly: true).accepts(minimax),
          isTrue);
      expect(
          const CatalogBrowseFilter(reasoningOnly: true).accepts(minimax),
          isTrue);
      expect(const CatalogBrowseFilter(category: 'text').accepts(unknown),
          isFalse);
      // Без фильтров неизвестная модель не прячется.
      expect(const CatalogBrowseFilter().accepts(unknown), isTrue);
    });

    test('вход картинок не доказывает генерацию: тип остаётся текстом', () {
      expect(modelFacts(minimax.entry).category, 'text');
      expect(modelFacts(minimax.entry).imageInput, isTrue);
      expect(
        const CatalogBrowseFilter(category: 'image').accepts(minimax),
        isFalse,
      );
    });
  });

  group('секции', () {
    test('embeddings и служебные не в основном списке, доступны поиском', () {
      final chat = _item(_entry('deepseek/deepseek-v3.2',
          priceIn: 5, priceOut: 15));
      final embed = _item(_entry(
        'vendor/text-embedding-3',
        type: 'embedding',
        priceIn: 1,
      ));
      final sections = buildCatalogSections(
        <CatalogBrowseItem>[chat, embed],
        filter: const CatalogBrowseFilter(),
        favoriteKeys: const <String>{},
        recentKeys: const <String>[],
      );
      expect(sections.main.map((i) => i.modelId),
          contains('deepseek/deepseek-v3.2'));
      expect(sections.main.map((i) => i.modelId),
          isNot(contains('vendor/text-embedding-3')));
      expect(sections.other.map((i) => i.modelId),
          contains('vendor/text-embedding-3'));

      final searched = buildCatalogSections(
        <CatalogBrowseItem>[chat, embed],
        filter: const CatalogBrowseFilter(query: 'embedding'),
        favoriteKeys: const <String>{},
        recentKeys: const <String>[],
      );
      expect(searched.other.map((i) => i.modelId),
          contains('vendor/text-embedding-3'));
    });

    test('одна модель у Polza и RouterAI не смешивается', () {
      final polza = _item(_entry('vendor/model-x', priceIn: 10, priceOut: 20));
      final router = _item(
        _entry('vendor/model-x', priceIn: 8, priceOut: 16),
        connectionId: 'routerai',
        providerId: 'routerai',
        providerLabel: 'RouterAI',
      );
      expect(polza.key, isNot(router.key));
      final sections = buildCatalogSections(
        <CatalogBrowseItem>[polza, router],
        filter: const CatalogBrowseFilter(),
        favoriteKeys: <String>{router.key},
        recentKeys: <String>[polza.key],
      );
      expect(sections.main.length, 2);
      expect(sections.favorites.single.providerId, 'routerai');
      expect(sections.recent.single.providerId, 'polza');
      final onlyRouter = buildCatalogSections(
        <CatalogBrowseItem>[polza, router],
        filter: const CatalogBrowseFilter(providerId: 'routerai'),
        favoriteKeys: const <String>{},
        recentKeys: const <String>[],
      );
      expect(onlyRouter.main.single.providerLabel, 'RouterAI');
      expect(priceLabel(router.entry), contains('8,00'));
      expect(priceLabel(polza.entry), contains('10,00'));
    });

    test('рекомендуемые с причинами, русскоязычная семья впереди', () {
      final giga = _item(_entry(
        'GigaChat-3-Pro',
        modalities: const <String>['text', 'image'],
        supportedParams: const <String>['tools'],
        supportsTools: true,
        priceIn: 100,
        priceOut: 100,
        contextLength: 131072,
      ));
      final plain = _item(_entry('vendor/plain-1', priceIn: 1, priceOut: 2));
      final sections = buildCatalogSections(
        <CatalogBrowseItem>[plain, giga],
        filter: const CatalogBrowseFilter(),
        favoriteKeys: const <String>{},
        recentKeys: const <String>[],
      );
      expect(sections.recommended.first.modelId, 'GigaChat-3-Pro');
      final reasons = recommendationOf(giga).reasons.join('; ');
      expect(reasons, contains('хорошо работает с русским'));
      expect(reasons, contains('понимает картинки'));
      expect(sections.main.first.modelId, 'GigaChat-3-Pro');
    });

    test('цена неизвестна — нет данных, а не ноль', () {
      expect(priceLabel(_entry('vendor/no-price')), isNull);
      expect(
        priceLabel(_entry('vendor/free', priceIn: 0, priceOut: 0)),
        contains('0,00'),
      );
    });
  });

  group('избранное и недавние', () {
    test('переживают перезапуск (новый экземпляр хранилища)', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      const polzaIdentity = ModelIdentity(
        connectionId: 'polza',
        providerId: 'polza',
        modelId: 'vendor/model-x',
      );
      const routerIdentity = ModelIdentity(
        connectionId: 'routerai',
        providerId: 'routerai',
        modelId: 'vendor/model-x',
      );
      final first = ModelCatalogUserStore();
      await first.load();
      await first.toggleFavorite(polzaIdentity);
      await first.recordRecent(routerIdentity);
      await first.recordRecent(polzaIdentity);

      // «Перезапуск»: новый экземпляр читает то же хранилище.
      final second = ModelCatalogUserStore();
      await second.load();
      expect(second.isFavorite(polzaIdentity), isTrue);
      // Та же строка модели у другого провайдера — не избранная.
      expect(second.isFavorite(routerIdentity), isFalse);
      expect(second.recentKeys, <String>[
        polzaIdentity.key,
        routerIdentity.key,
      ]);
    });
  });

  group('офлайн-кэш', () {
    test('кэш с датой отдаётся без сети, устаревание честно видно', () {
      final service = ProviderCatalogService();
      final syncedAt = DateTime(2026, 12, 28, 10, 30);
      service.debugSeedCache(
        'polza',
        <CatalogEntry>[_entry('minimax/minimax-m4', priceIn: 10)],
        syncedAt,
      );
      expect(service.cachedConnectionIds(), contains('polza'));
      expect(service.cachedEntriesForId('polza').single.id,
          'minimax/minimax-m4');
      expect(service.lastSyncedAt('polza'), syncedAt);
      expect(catalogSyncDateLabel(syncedAt), '28.12.2026 10:30');
      expect(
        isStaleCatalog(syncedAt, now: DateTime(2026, 12, 30, 10, 30)),
        isTrue,
      );
      expect(
        isStaleCatalog(syncedAt, now: DateTime(2026, 12, 28, 12, 0)),
        isFalse,
      );
      expect(isStaleCatalog(null), isTrue);
    });
  });

  testWidgets('экран: поиск, embeddings в остальных, детали, выбор',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final store = ModelCatalogUserStore();
    final items = <CatalogBrowseItem>[
      _item(_entry(
        'minimax/minimax-m4',
        modalities: const <String>['text', 'image'],
        supportedParams: const <String>['tools', 'web_search'],
        supportsTools: true,
        priceIn: 10,
        priceOut: 40,
      )),
      _item(_entry('vendor/text-embedding-3', type: 'embedding', priceIn: 1)),
    ];
    CatalogBrowseItem? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: ModelCatalogScreen(
          itemsLoader: () async => items,
          pickHandler: (item) async {
            picked = item;
            return null;
          },
          userStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Каталог моделей'), findsOneWidget);
    expect(find.text('MiniMax M4'), findsWidgets);
    expect(find.textContaining('Polza AI'), findsWidgets);
    // Embeddings не в основном списке: раздел свёрнут (ниже экрана
    // ленивого списка — прокручиваем к нему).
    expect(find.text('Text Embedding 3'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.textContaining('Остальные модели'), findsOneWidget);
    expect(find.text('Text Embedding 3'), findsNothing);

    // Поиск по id находит embedding в остальных.
    await tester.enterText(
      find.byType(TextField),
      'text-embedding-3',
    );
    await tester.pumpAndSettle();
    expect(find.text('Text Embedding 3'), findsOneWidget);

    // Поиск по человеческому имени.
    await tester.enterText(find.byType(TextField), 'MiniMax M4');
    await tester.pumpAndSettle();
    expect(find.text('MiniMax M4'), findsWidgets);

    // Детали: точный id и источник фактов.
    await tester.tap(find.byTooltip('Подробнее о модели').first);
    await tester.pumpAndSettle();
    expect(find.text('minimax/minimax-m4'), findsOneWidget);
    expect(find.text('каталог подключения'), findsWidgets);
    await tester.ensureVisible(find.text('Выбрать модель'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать модель'));
    await tester.pumpAndSettle();
    expect(picked?.modelId, 'minimax/minimax-m4');
    expect(picked?.providerId, 'polza');
    // Выбор записан в недавние.
    expect(store.recentKeys, contains(picked!.key));
  });
}
