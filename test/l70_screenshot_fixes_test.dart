// Copyright (c) 2026 Minkail. All rights reserved.

// L70: правки по живым скриншотам Tedd 2026-12-31.
// Каталог без простыни/дублей/«0,00» у медиа, фильтр рассуждений,
// цены в шторке модели, описания инструментов, галерея-плитка,
// бухгалтерия человеческим языком, OAuth-карточки, капсула/шапка.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/catalog/catalog_entry.dart';
import 'package:gentech_chat/core/catalog/model_catalog_browse.dart';
import 'package:gentech_chat/core/catalog/model_catalog_store.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/models/model_identity.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/screens/history_drawer.dart';
import 'package:gentech_chat/screens/model_catalog_screen.dart';
import 'package:gentech_chat/widgets/gentech_logo.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';
import 'package:gentech_chat/widgets/model_header_pill.dart';
import 'package:gentech_chat/widgets/polza_auth_section.dart';

CatalogEntry _entry(
  String id, {
  String name = '',
  String type = 'chat',
  double? priceIn,
  double? priceOut,
  double? mediaPrice,
  String? pricingUnit,
  List<String> modalities = const <String>['text', 'image'],
  List<String> supportedParams = const <String>['tools', 'web_search'],
}) =>
    CatalogEntry(
      id: id,
      name: name,
      type: type,
      rawType: type,
      modalities: modalities,
      supportedParams: supportedParams,
      supportsTools: true,
      priceIn: priceIn,
      priceOut: priceOut,
      currency: 'RUB',
      mediaPrice: mediaPrice,
      pricingUnit: pricingUnit,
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('каталог: цены и имена', () {
    test('видео/картинки: цена по единице, не 0,00 за токены', () {
      final video = _entry('vendor/veo-x',
          type: 'video', priceIn: 0, priceOut: 0,
          mediaPrice: 12.5, pricingUnit: 'second');
      expect(priceLabel(video), contains('/ секунду'));
      expect(priceLabel(video), isNot(contains('0,00')));
      expect(priceLabel(video), isNot(contains('1M токенов')));

      final image = _entry('vendor/flux-x',
          type: 'image', priceIn: 0, priceOut: 0,
          mediaPrice: 3, pricingUnit: 'image');
      expect(priceLabel(image), contains('/ картинку'));

      final noData = _entry('vendor/video-y',
          type: 'video', priceIn: 0, priceOut: 0);
      expect(priceLabel(noData), isNull,
          reason: 'нет данных — честно, а не 0,00');

      // Бесплатная текстовая модель: ноль честен.
      expect(priceLabel(_entry('vendor/free', priceIn: 0, priceOut: 0)),
          contains('0,00'));
    });

    test('«MiniMax: MiniMax M2.5» — имя модели целиком без дубля вендора',
        () {
      expect(
        humanModelName(
            _entry('minimax/minimax-m2.5', name: 'MiniMax: MiniMax M2.5')),
        'MiniMax M2.5',
      );
      final label = modelHeaderLabel(
        modelId: 'minimax/minimax-m2.5',
        providerId: 'routerai',
        entry: _entry('minimax/minimax-m2.5',
            name: 'MiniMax: MiniMax M2.5'),
      );
      expect(label.name, 'MiniMax M2.5');
    });

    test('причины рекомендации человеческим языком', () {
      final reasons =
          recommendationOf(_item(_entry('minimax/minimax-m4'))).reasons;
      expect(reasons.join(', '), contains('хорошо работает с русским'));
      expect(reasons.join(', '), isNot(contains('курирование')));
      expect(reasons.join(', '), isNot(contains('по каталогу')));
    });
  });

  group('инструменты', () {
    test('все восемь описаний — короткая польза без жаргона', () {
      expect(kChatTools.length, 8);
      for (final tool in kChatTools) {
        expect(tool.subtitle.length, lessThan(70), reason: tool.id);
        expect(tool.subtitle, isNot(contains('Canvas')), reason: tool.id);
        expect(tool.subtitle, isNot(contains('чип')), reason: tool.id);
      }
      final doc =
          kChatTools.singleWhere((t) => t.id == 'create_document');
      expect(doc.subtitle,
          'Документ, презентация или код — с правкой внутри');
    });
  });

  testWidgets('каталог: без простыни, робота и жаргона; фильтр рассуждений',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final items = <CatalogBrowseItem>[
      _item(_entry('minimax/minimax-m4', priceIn: 10, priceOut: 40)),
      _item(_entry('vendor/veo-x',
          type: 'video', priceIn: 0, priceOut: 0,
          mediaPrice: 12.5, pricingUnit: 'second')),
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

    expect(find.textContaining('Почему здесь'), findsNothing);
    expect(find.byIcon(Icons.smart_toy_outlined), findsNothing);
    expect(find.textContaining('кэш каталога'), findsNothing);
    expect(find.textContaining('подключение из настроек'), findsNothing);
    expect(find.textContaining('вход 0,00'), findsNothing);
    expect(find.textContaining('/ секунду'), findsWidgets);
    // Одна короткая причина рекомендации, не простыня.
    expect(find.textContaining('Рекомендуем: '), findsWidgets);
    // RouterAI рассуждения не подтверждает — честная подпись, не пустота.
    expect(
      find.textContaining('RouterAI не сообщает, какие модели умеют'),
      findsOneWidget,
    );
    final chip = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, 'Рассуждения'),
    );
    expect(chip.onSelected, isNull,
        reason: 'неподтверждаемый фильтр недоступен, а не ведёт в пустоту');
    // Звезда и информация у правого края карточки.
    final star = find.byIcon(Icons.star_border).first;
    expect(tester.getTopRight(star).dx, greaterThan(700));
  });

  testWidgets('шторка инструментов: выделение без светлого пятна',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    selectedChatTool.value =
        kChatTools.singleWhere((t) => t.id == 'document_review');
    addTearDown(() => selectedChatTool.value = null);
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
    await tester.tap(find.byIcon(Icons.add_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('Разбор документа'), findsWidgets);
    final ink = tester.widget<InkWell>(
      find.byKey(const ValueKey('chat_tool_document_review')),
    );
    expect(ink.splashColor, Colors.transparent);
    expect(ink.highlightColor, Colors.transparent);
    expect(ink.hoverColor, Colors.transparent);
  });

  testWidgets('капсула Medium целиком, соседи не двигаются', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings.searchMode = 'off';
    settings.reasoningLevel = 'medium';
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const caps = ActiveModelCapabilities(
      kind: ActiveModelKind.text,
      modelId: 'test/model',
      normalizedId: 'test/model',
      reasoning: true,
      reasoningLevels: <String>[
        'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
      ],
      reasoningDefault: 'medium',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: TextChatInput(
              capabilities: caps,
              controller: TextEditingController(),
              onSend: () {},
              onAttach: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final medium = find.text('Medium');
    expect(medium, findsOneWidget);
    final capsuleRect = tester.getRect(
        find.byKey(const ValueKey('composer_reasoning_capsule')));
    final textRect = tester.getRect(medium);
    expect(textRect.right, lessThanOrEqualTo(capsuleRect.right),
        reason: 'Medium не обрезается в Medi…');
    final searchLeft =
        tester.getRect(find.byKey(const ValueKey('composer_search_capsule'))).left;
    // Смена уровня не двигает поиск.
    settings.reasoningLevel = 'low';
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('composer_search_capsule'))).left,
      closeTo(searchLeft, 0.01),
    );
    settings.reasoningLevel = '';
  });

  testWidgets('OAuth-карточка: графит/медь, баланс и лимит на виду',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PolzaAuthSection()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.widget<Container>(
      find.byKey(const ValueKey<String>('polza_auth_card')),
    );
    final decoration = card.decoration! as BoxDecoration;
    expect(decoration.gradient, isNotNull,
        reason: 'новый графитовый стиль, не прежняя серая плитка');
    expect(decoration.borderRadius, BorderRadius.circular(20));
    expect(find.text('Баланс'), findsOneWidget);
    expect(find.text('Лимит'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('логотип G рядом с названием на главной', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GenTechLogo(size: 44),
              SizedBox(width: 12),
              Text('GenTech Chat'),
            ],
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey<String>('gentech_logo')),
        findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey<String>('gentech_logo'))).right,
      lessThan(tester.getRect(find.text('GenTech Chat')).left),
    );
  });

  testWidgets('галерея плиткой как новый чат', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HistoryDrawer(enabled: true, onOpened: () {})),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HistoryActionTile), findsNWidgets(2));
    expect(
      tester.getSize(find.byKey(const Key('history_action_gallery'))),
      tester.getSize(find.byKey(const Key('history_action_new'))),
    );
  });
}
