// Визуал левого меню (вариант 1 макета): тёплый графит/медь,
// медная кнопка «Новый чат», разделы капсом, текущий чат выделен,
// L68: «Галерея» наверху у «Нового чата», подписи под GenTech нет.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/models/chat.dart';
import '../lib/screens/history_drawer.dart';
import '../lib/theme.dart';

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  setUp(() {
    store.chats.clear();
    store.current = null;
  });

  tearDown(() {
    store.chats.clear();
    store.current = null;
    settings.paletteId = 'dark';
  });

  Future<void> pumpDrawer(WidgetTester tester) async {
    final chat = Chat(
      id: 'menu-style-1',
      title: 'Предел Хэйфлика',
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

  testWidgets('MENU-STYLE-DARK: тёмное меню, текущий чат выделен',
      (tester) async {
    settings.paletteId = 'dark';
    await pumpDrawer(tester);

    expect(find.text('GenTech'), findsOneWidget);
    expect(find.text('СЕГОДНЯ'), findsOneWidget);
    expect(find.text('Предел Хэйфлика'), findsOneWidget);
    expect(find.text('Новый чат'), findsOneWidget);
    expect(find.text('Галерея'), findsOneWidget);

    final drawer = tester.widget<Drawer>(find.byType(Drawer));
    expect(drawer.backgroundColor, palettes.first.bg);

    final box = tester
        .widget<Container>(find.byKey(const Key('history_action_new')));
    final deco = box.decoration! as BoxDecoration;
    expect(deco.color, palettes.first.accent);

    final tile = tester.widget<ListTile>(
      find.ancestor(
        of: find.text('Предел Хэйфлика'),
        matching: find.byType(ListTile),
      ),
    );
    expect(tile.selected, isTrue);
    expect(tile.selectedTileColor, palettes.first.userBg);

    // L68: галерея наверху, выше списка чатов; подписи нет.
    expect(find.text('чат-бот · Polza + RouterAI'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Галерея')).dy,
      lessThan(tester.getTopLeft(find.text('Предел Хэйфлика')).dy),
    );
  });

  testWidgets('MENU-STYLE-LIGHT: светлая тема не сломана', (tester) async {
    settings.paletteId = 'light';
    await pumpDrawer(tester);

    final light = palettes.firstWhere((p) => p.id == 'light');
    final drawer = tester.widget<Drawer>(find.byType(Drawer));
    expect(drawer.backgroundColor, light.bg);
    final box = tester
        .widget<Container>(find.byKey(const Key('history_action_new')));
    expect((box.decoration! as BoxDecoration).color, light.accent);
    expect(find.text('Предел Хэйфлика'), findsOneWidget);
  });

  testWidgets('MENU-STYLE-NEW: кнопка нового чата работает как раньше',
      (tester) async {
    settings.paletteId = 'dark';
    await pumpDrawer(tester);
    final before = store.chats.length;
    await tester.tap(find.text('Новый чат'));
    await tester.pumpAndSettle();
    // Новый чат создаётся лениво или сразу — главное, меню закрылось
    // и прежний чат не потерян.
    expect(find.text('GenTech'), findsNothing);
    expect(store.chats.length, greaterThanOrEqualTo(before));
    expect(
      store.chats.any((c) => c.id == 'menu-style-1'),
      isTrue,
    );
  });
}
