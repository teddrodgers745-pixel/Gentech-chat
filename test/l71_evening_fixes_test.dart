// Copyright (c) 2026 Minkail. All rights reserved.

// Вечерние правки Tedd 2026-12-31 (скриншоты #1116): нейтральная
// скрепка/плюс, крупные капсулы целиком («Поиск», не «По…»),
// читаемая модель наверху, меню карточками + поиск по чатам,
// каталог без дублей и непонятных подписей, цены вход+выход.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/catalog_entry.dart';
import 'package:gentech_chat/core/catalog/model_catalog_browse.dart';
import 'package:gentech_chat/core/catalog/model_catalog_store.dart';
import 'package:gentech_chat/core/catalog/parsing/polza_parser.dart';
import 'package:gentech_chat/core/catalog/provider_catalog_service.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/models/model_identity.dart';
import 'package:gentech_chat/models/chat.dart';
import 'package:gentech_chat/screens/history_drawer.dart';
import 'package:gentech_chat/screens/model_catalog_screen.dart';
import 'package:gentech_chat/theme.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';
import 'package:gentech_chat/widgets/model_header_pill.dart';

CatalogEntry _entry(
  String id, {
  String name = '',
  double? priceIn,
  double? priceOut,
}) =>
    CatalogEntry(
      id: id,
      name: name,
      type: 'chat',
      rawType: 'chat',
      modalities: const <String>['text', 'image'],
      supportedParams: const <String>['tools'],
      supportsTools: true,
      priceIn: priceIn,
      priceOut: priceOut,
      currency: 'RUB',
      contextLength: 200000,
      capabilitiesSource: CatalogSources.connection,
    );

CatalogBrowseItem _item(
  CatalogEntry entry, {
  String connectionId = 'routerai',
  String providerId = 'routerai',
  String providerLabel = 'RouterAI',
  String connectionLabel = '',
  bool selectable = true,
}) =>
    CatalogBrowseItem(
      entry: entry,
      identity: ModelIdentity(
        connectionId: connectionId,
        providerId: providerId,
        modelId: entry.id,
      ),
      providerLabel: providerLabel,
      connectionLabel: connectionLabel,
      baseUrl: selectable ? 'https://example.invalid/v1' : '',
      apiKey: selectable ? 'test' : '',
    );

const _caps = ActiveModelCapabilities(
  kind: ActiveModelKind.text,
  modelId: 'test/model',
  normalizedId: 'test/model',
  reasoning: true,
  reasoningLevels: <String>[
    'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
  ],
  reasoningDefault: 'medium',
);

Future<void> _pumpComposer(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: TextChatInput(
            capabilities: _caps,
            controller: TextEditingController(),
            onSend: () {},
            onAttach: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    store.chats.clear();
    store.current = null;
  });
  tearDown(() {
    store.chats.clear();
    store.current = null;
    settings.paletteId = 'dark';
    settings.reasoningLevel = '';
    settings.searchMode = 'off';
  });

  testWidgets('скрепка и плюс нейтральные в обеих темах', (tester) async {
    for (final paletteId in <String>['dark', 'light']) {
      settings.paletteId = paletteId;
      await _pumpComposer(tester, 400);
      final p = settings.palette;
      Color? fgOf(IconData icon) => tester
          .widget<IconButton>(
              find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton)))
          .style
          ?.foregroundColor
          ?.resolve(<WidgetState>{});
      expect(fgOf(Icons.attach_file), p.neutralIcon, reason: paletteId);
      expect(fgOf(Icons.add_rounded), p.neutralStrong, reason: paletteId);
      // Нейтральный = каналы равны, тёплого/медного оттенка нет.
      for (final c in <Color>[p.neutralIcon, p.neutralStrong]) {
        expect(c.r, closeTo(c.g, 0.02), reason: '$paletteId $c');
        expect(c.g, closeTo(c.b, 0.03), reason: '$paletteId $c');
        expect(c, isNot(p.accent));
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('капсулы целиком на 360 и 320, соседи неподвижны',
      (tester) async {
    settings.searchMode = 'provider';
    settings.reasoningLevel = 'medium';
    for (final width in <double>[360, 320]) {
      await _pumpComposer(tester, width);
      expect(tester.takeException(), isNull, reason: 'width=$width');
      final searchText = tester.widget<Text>(find.text('Поиск'));
      expect(searchText.overflow, isNot(TextOverflow.ellipsis));
      final searchCapsule = tester
          .getRect(find.byKey(const ValueKey('composer_search_capsule')));
      final searchRect = tester.getRect(find.text('Поиск'));
      expect(searchRect.right, lessThanOrEqualTo(searchCapsule.right + 0.5),
          reason: '«Поиск» целиком при $width, не «По…»');
      expect(searchRect.left, greaterThanOrEqualTo(searchCapsule.left - 0.5));
      final mediumRect = tester.getRect(find.text('Medium'));
      final reasoningCapsule = tester
          .getRect(find.byKey(const ValueKey('composer_reasoning_capsule')));
      expect(mediumRect.right,
          lessThanOrEqualTo(reasoningCapsule.right + 0.5));
      // Крупные капсулы, как на старом скриншоте: высота 44.
      expect(reasoningCapsule.height, 44);
      expect(searchCapsule.height, 44);
      // Отправка внутри поля (не за правым краем экрана).
      final sendRect = tester.getRect(find.byIcon(Icons.send_rounded));
      expect(sendRect.right, lessThanOrEqualTo(width));
      // Смена уровня не двигает поиск и отправку.
      final searchLeft = searchCapsule.left;
      settings.reasoningLevel = 'minimal';
      await tester.pumpAndSettle();
      expect(
        tester
            .getRect(find.byKey(const ValueKey('composer_search_capsule')))
            .left,
        closeTo(searchLeft, 0.01),
        reason: 'соседи неподвижны при $width',
      );
      expect(tester.getRect(find.byIcon(Icons.send_rounded)).right,
          closeTo(sendRect.right, 0.01));
      settings.reasoningLevel = 'medium';
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('модель наверху крупно и целиком', (tester) async {
    settings
      ..baseUrl = 'https://routerai.ru/api/v1'
      ..apiKey = 'test'
      ..model = 'minimax/minimax-m4';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            toolbarHeight: 86,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Новый чат'),
                ModelHeaderPill(onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final text = tester.widget<Text>(
        find.byKey(const ValueKey<String>('model_header_name')));
    expect(text.style?.fontSize, 15);
    expect(find.textContaining('MiniMax M4'), findsOneWidget);
    expect(find.textContaining('RouterAI'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('меню: карточки в ряд обе темы, поиск по чатам',
      (tester) async {
    for (final paletteId in <String>['dark', 'light']) {
      settings.paletteId = paletteId;
      store.chats
        ..clear()
        ..addAll(<Chat>[
          Chat(
              id: 'a',
              title: 'Предел Хэйфлика',
              createdAt: DateTime.now()),
          Chat(id: 'b', title: 'Салют бро', createdAt: DateTime.now()),
        ]);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
              body: HistoryDrawer(enabled: true, onOpened: () {})),
        ),
      );
      await tester.pumpAndSettle();
      final p = settings.palette;
      final newBox = tester.widget<Container>(
          find.byKey(const Key('history_action_new')));
      final galleryBox = tester.widget<Container>(
          find.byKey(const Key('history_action_gallery')));
      expect((newBox.decoration! as BoxDecoration).color, p.accent,
          reason: paletteId);
      expect((galleryBox.decoration! as BoxDecoration).color, p.card,
          reason: 'галерея нейтральная, не медная плита: $paletteId');
      expect(
        tester.getSize(find.byKey(const Key('history_action_gallery'))),
        tester.getSize(find.byKey(const Key('history_action_new'))),
      );
      expect(
        tester.getTopLeft(find.byKey(const Key('history_action_gallery'))).dy,
        closeTo(
            tester.getTopLeft(find.byKey(const Key('history_action_new'))).dy,
            0.01),
      );
      expect(find.text('чат-бот · Polza + RouterAI'), findsNothing);

      // Поиск живьём по названию.
      await tester.enterText(
          find.byKey(const ValueKey('history_chat_search')), 'хэйф');
      await tester.pumpAndSettle();
      expect(find.text('Предел Хэйфлика'), findsOneWidget);
      expect(find.text('Салют бро'), findsNothing);
      // Пустой результат честно.
      await tester.enterText(
          find.byKey(const ValueKey('history_chat_search')), 'неттакого');
      await tester.pumpAndSettle();
      expect(find.text('Ничего не нашлось'), findsOneWidget);
      // Сброс возвращает список.
      await tester.tap(find.byTooltip('Сбросить поиск'));
      await tester.pumpAndSettle();
      expect(find.text('Предел Хэйфлика'), findsOneWidget);
      expect(find.text('Салют бро'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  group('каталог: дубли и подписи', () {
    test('недоступный дубль рабочей модели убирается по modelId', () {
      final items = dedupeCatalogItems(<CatalogBrowseItem>[
        _item(_entry('qwen/qwen3.7-flash', priceIn: 3.24, priceOut: 14.03),
            connectionId: 'global',
            providerId: 'custom',
            providerLabel: 'Подключение из настроек',
            connectionLabel: 'подключите, чтобы выбрать',
            selectable: false),
        _item(_entry('qwen/qwen3.7-flash', priceIn: 3.24, priceOut: 14.03)),
      ]);
      expect(items.length, 1);
      expect(items.single.providerLabel, 'RouterAI');
      expect(items.single.selectable, isTrue);
    });

    test('одна модель у двух рабочих провайдеров остаётся обеими', () {
      final items = dedupeCatalogItems(<CatalogBrowseItem>[
        _item(_entry('qwen/qwen3.7-flash', priceIn: 3, priceOut: 14)),
        _item(_entry('qwen/qwen3.7-flash', priceIn: 4, priceOut: 15),
            connectionId: 'polza',
            providerId: 'polza',
            providerLabel: 'Polza AI'),
      ]);
      expect(items.length, 2);
    });

    testWidgets('причина рекомендации целиком, без непонятных подписей',
        (tester) async {
      final items = <CatalogBrowseItem>[
        _item(_entry('qwen/qwen3.7-flash',
            name: 'Qwen3.7 Flash', priceIn: 3.24, priceOut: 14.03)),
        _item(_entry('vendor/only-polza', name: 'Only Polza'),
            connectionId: 'polza',
            providerId: 'polza',
            providerLabel: 'Polza AI',
            connectionLabel: 'подключите, чтобы выбрать',
            selectable: false),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ModelCatalogScreen(
            itemsLoader: () async => items,
            pickHandler: (_) async => null,
            userStore: ModelCatalogUserStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Своё подключение'), findsNothing);
      expect(find.textContaining('сейчас недоступна'), findsNothing);
      expect(find.textContaining('подключите, чтобы выбрать'),
          findsWidgets);
      final reason = find.textContaining('Рекомендуем: ');
      expect(reason, findsWidgets);
      final reasonText = tester.widget<Text>(reason.first);
      expect(reasonText.overflow, isNot(TextOverflow.ellipsis),
          reason: 'причина не обрезается в «с р…»');
      expect(reasonText.maxLines, greaterThan(1));
    });
  });

  group('цены вход+выход', () {
    test('priceLabel: обе стороны, отсутствующая — нет данных', () {
      expect(priceLabel(_entry('a/b', priceIn: 3.24, priceOut: 14.03)),
          contains('выход 14,03'));
      final onlyIn = priceLabel(_entry('a/b', priceIn: 3.24));
      expect(onlyIn, contains('вход 3,24'));
      expect(onlyIn, contains('выход: нет данных'));
      expect(onlyIn, isNot(contains('0,00')));
    });

    test('Polza: выход из top_provider не теряется', () {
      final entry = PolzaParser.parseEntry(<String, dynamic>{
        'id': 'vendor/model-x',
        'type': 'chat',
        'pricing': <String, dynamic>{
          'prompt_per_million': '3.24',
          'currency': 'RUB',
        },
        'top_provider': <String, dynamic>{
          'pricing': <String, dynamic>{
            'completion_per_million': '14.03',
            'currency': 'RUB',
          },
        },
      }, 'polza');
      expect(entry, isNotNull);
      expect(entry!.priceIn, closeTo(3.24, 0.001));
      expect(entry.priceOut, closeTo(14.03, 0.001));
    });

    test('общий парсер: стороны из разных мест записи', () {
      final entry = ProviderCatalogService.parseEntry(
        <String, dynamic>{
          'id': 'vendor/model-x',
          'type': 'chat',
          'pricing': <String, dynamic>{'prompt_per_million': 3.24},
          'top_provider': <String, dynamic>{
            'pricing': <String, dynamic>{
              'completion_per_million': 14.03,
              'currency': 'RUB',
            },
          },
        },
        const CatalogConnection(
          id: 'test',
          baseUrl: 'https://example.invalid/v1',
          apiKey: 'test',
        ),
      );
      expect(entry.priceIn, closeTo(3.24, 0.001));
      expect(entry.priceOut, closeTo(14.03, 0.001));
    });

    test('RouterAI: вход и выход по pricing_units token', () {
      final entry = ProviderCatalogService.parseCatalogResponse(
        '{"data":[{"id":"qwen/qwen3.7-flash","type":"chat",'
        '"pricing":{"prompt":0.00000324,"completion":0.00001403},'
        '"pricing_units":{"prompt":"token","completion":"token"}}]}',
        const CatalogConnection(
          id: 'routerai',
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'test',
        ),
      ).single;
      expect(entry.priceIn, closeTo(3.24, 0.001));
      expect(entry.priceOut, closeTo(14.03, 0.001));
      expect(priceLabel(entry), contains('выход 14,03'));
    });
  });

  test('палитры: нейтральные цвета без тёплого оттенка', () {
    for (final p in palettes) {
      expect(p.neutralIcon.r, closeTo(p.neutralIcon.b, 0.03), reason: p.id);
      expect(p.neutralStrong.r, closeTo(p.neutralStrong.b, 0.03),
          reason: p.id);
    }
  });
}
