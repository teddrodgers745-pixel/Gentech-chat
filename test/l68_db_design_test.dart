// Copyright (c) 2026 Minkail. All rights reserved.

// L68 (Tedd, 2026-12-31): база первой + дизайн по скриншотам.
// 1) PRAGMA journal_mode = DELETE возвращает строку, Android
//    SQLite отклоняет её через execute (execSQL) — база на
//    телефоне не открывалась. Все PRAGMA — rawQuery; статический
//    тест ловит возврат execute, живой тест на телефоне —
//    финальное доказательство (CI Android SQLite не имеет).
// 2) Меню без подписи, галерея наверху; плюс/скрепка нейтральные,
//    отправка — самолётик; логотип G вместо спидометра; цена и
//    источники одной зоной, повтор подписан платным; название
//    чата документа из темы; человеческое имя модели.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../lib/app_state.dart';
import '../lib/core/catalog/catalog_entry.dart';
import '../lib/core/catalog/model_catalog_browse.dart';
import '../lib/core/finance/finance_ledger.dart';
import '../lib/core/history/history_db.dart';
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/message_part.dart';
import '../lib/features/canvas/file_intent.dart';
import '../lib/models/chat.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/history_drawer.dart';
import '../lib/widgets/gentech_logo.dart';
import '../lib/widgets/inputs/text_chat_input.dart';
import '../lib/widgets/message_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    store.chats.clear();
    store.current = null;
    settings.paletteId = 'dark';
  });

  group('L68 база', () {
    test('ни одного PRAGMA через execute в lib/, journal_mode — rawQuery',
        () {
      final offenders = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final text = entity.readAsStringSync();
        if (RegExp(r"\.execute\(\s*'PRAGMA").hasMatch(text)) {
          offenders.add(entity.path);
        }
      }
      expect(offenders, isEmpty,
          reason: 'PRAGMA через execute падает на Android SQLite');
      final history =
          File('lib/core/history/history_db.dart').readAsStringSync();
      expect(history, contains("rawQuery('PRAGMA journal_mode = DELETE')"));
      expect(history, contains("rawQuery('PRAGMA foreign_keys = ON')"));
      expect(history, contains("rawQuery('PRAGMA synchronous = FULL')"));
    });

    test('база открывается, мигрирует JSON-историю, журнал открывается',
        () async {
      final dir = Directory.systemTemp.createTempSync('gentech_l68_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final db = HistoryDb(path: '${dir.path}/history.db');
      final rawChats = <dynamic>[
        <String, dynamic>{
          'id': 'c1',
          'title': 'Старый чат',
          'updatedAt': '2026-12-01T10:00:00.000',
          'createdAt': '2026-12-01T09:00:00.000',
          'modelId': '',
          'modelConnectionId': '',
          'modelProviderId': '',
          'totalCost': 0,
          'messages': <dynamic>[
            <String, dynamic>{
              'id': 'm1',
              'role': 'user',
              'content': 'привет',
              'reasoning': '',
              'parts': <dynamic>[],
              'createdAt': '2026-12-01T10:00:00.000',
            },
          ],
        },
      ];
      final receipt = await db.migrate(
        rawChats: rawChats,
        sourceRaw: jsonEncode(rawChats),
        sourceKind: 'shared_preferences_json',
        currentChatId: 'c1',
      );
      expect(receipt.chatCount, 1);
      expect((await db.loadMessages('c1')).single.content, 'привет');
      // Журнал ходит в ту же базу: открывается без баннера.
      final ledger = FinanceLedger(historyDb: db);
      await ledger.ensureInitialized();
      expect(await ledger.ledgerStartedAt(), isNotNull);
      await db.close();
      // Переоткрытие той же базы (как после обновления приложения).
      final reopened = HistoryDb(path: '${dir.path}/history.db');
      expect((await reopened.receipt())?.chatCount, 1);
      await reopened.close();
    });
  });

  group('L68 дизайн', () {
    Future<void> pumpDrawer(WidgetTester tester) async {
      final chat = Chat(
        id: 'l68-1',
        title: 'Чат',
        createdAt: DateTime.now(),
      );
      store.chats.add(chat);
      store.current = chat;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            drawer: HistoryDrawer(enabled: true, onOpened: () {}),
            body: Builder(
              builder: (context) => IconButton(
                icon: const Icon(Icons.menu),
                onPressed: () => Scaffold.of(context).openDrawer(),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
    }

    testWidgets('меню: нет подписи, галерея наверху у «Нового чата»',
        (tester) async {
      await pumpDrawer(tester);
      expect(find.text('чат-бот · Polza + RouterAI'), findsNothing);
      final gallery =
          tester.getTopLeft(find.byKey(const Key('history_action_gallery')));
      final newChat =
          tester.getTopLeft(find.byKey(const Key('history_action_new')));
      final chatRow = tester.getTopLeft(find.text('Чат'));
      // Вечер 2026-12-31: карточки в одном ряду рядом.
      expect(gallery.dy, closeTo(newChat.dy, 0.01));
      expect(gallery.dx, greaterThan(newChat.dx));
      expect(gallery.dy, lessThan(chatRow.dy),
          reason: 'галерея над списком чатов, а не внизу меню');
    });

    testWidgets('меню в светлой теме без подписи и с галереей наверху',
        (tester) async {
      settings.paletteId = 'light';
      await pumpDrawer(tester);
      expect(find.text('чат-бот · Polza + RouterAI'), findsNothing);
      expect(find.byKey(const Key('history_action_gallery')),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('плюс и скрепка нейтральные, отправка — самолётик',
        (tester) async {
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
      expect(find.byIcon(Icons.send_rounded), findsOneWidget);
      expect(find.byIcon(Icons.arrow_upward_rounded), findsNothing);
      final p = settings.palette;
      for (final icon in <IconData>[Icons.add_rounded, Icons.attach_file]) {
        final button = tester.widget<IconButton>(
          find.ancestor(
            of: find.byIcon(icon),
            matching: find.byType(IconButton),
          ),
        );
        final fg = button.style?.foregroundColor?.resolve(<WidgetState>{});
        // Вечер 2026-12-31: нейтральный серый/белый без тёплого
        // оттенка p.text.
        expect(fg, icon == Icons.add_rounded ? p.neutralStrong : p.neutralIcon,
            reason: 'иконка $icon нейтральная, не медная/жёлтая');
        expect(fg, isNot(p.accent));
      }
    });

    testWidgets('логотип G рисуется, спидометра нет', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: GenTechLogo(size: 64))),
      );
      expect(find.byKey(const ValueKey<String>('gentech_logo')),
          findsOneWidget);
      expect(find.byIcon(Icons.speed), findsNothing);
      final chatScreen =
          File('lib/screens/chat_screen.dart').readAsStringSync();
      expect(chatScreen, contains('GenTechLogo'));
      expect(chatScreen, isNot(contains('Icons.speed')));
    });

    testWidgets('цена и источники одной зоной, повтор платный',
        (tester) async {
      settings.setShowCost(true);
      final msg = ChatMessage(
        id: 'l68-msg',
        role: 'assistant',
        content: 'Ответ',
        parts: <MessagePart>[
          TextPart(
            '',
            cost: MessageCost(
              cost: 1.5,
              currency: 'RUB',
              promptTokens: 10,
              completionTokens: 20,
            ),
            sources: const <String>['https://example.com/a'],
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(message: msg, onRegenerate: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final zone = find.byKey(const ValueKey<String>('answer_meta_zone'));
      expect(zone, findsOneWidget);
      expect(
        find.descendant(of: zone, matching: find.textContaining('₽')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: zone, matching: find.text('Источники · 1')),
        findsOneWidget,
      );
      expect(find.text('Повторить · платно'), findsOneWidget);
    });

    test('название чата документа из темы, не из запроса', () {
      expect(documentChatTitleFromRequest('Сделай пдф про криспр'),
          'Криспр');
      // Тема как названа пользователем, без склонения в именительный.
      expect(
          documentChatTitleFromRequest('Презентация про историю Рима'),
          'Историю Рима');
      expect(documentChatTitleFromRequest('Сделай документ'), '');
      expect(documentChatTitleFromRequest(''), '');
    });

    test('человеческое имя модели вместо сырого id', () {
      final entry = CatalogEntry(
        connectionId: 'routerai',
        id: 'mistralai/mistral-5-flash',
        name: 'mistralai/mistral-5-flash',
      );
      final human = humanModelName(entry);
      expect(human, isNot(contains('/')));
      expect(human.toLowerCase(), contains('mistral'));
    });

    test('карточка документа как раньше: кнопки, 4 строки, без сохранения',
        () {
      final card =
          File('lib/widgets/document_file_card.dart').readAsStringSync();
      expect(card, contains("label: const Text('Открыть в Canvas')"));
      expect(card, contains("'Показать текст'"));
      expect(card, contains('maxLines: 4'));
      expect(card, isNot(contains("Text('Сохранить')")));
    });
  });
}
