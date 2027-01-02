// Тесты L6b-history-ui: группировка «Сегодня/Вчера», отсутствие дат
// справа, иконка типа слева, удаление ровно одного чата, выделение
// «Новый чат»/«Галерея».
//
// L6b-history-ui-heal1 (лог CI run 47944985194, шаг 9 Analyze Code,
// единственный error — argument_type_not_assignable на 18:44):
// SharedPreferences.setMockInitialValues принимает Map<String, Object>,
// а не Map<String, dynamic> — тип мока приведён к сигнатуре метода.
// Продакшен и проверяемые утверждения не менялись.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/models/message_part.dart';
import '../lib/models/chat.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/history_drawer.dart';

void main() {
  setUpAll(() {
    // Глобальные store/settings из app_state читают SharedPreferences:
    // в тестовом окружении подменяем их пустыми значениями.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Chat chatAt(DateTime createdAt, String id, {List<ChatMessage>? messages}) =>
      Chat(id: id, title: 'Чат $id', createdAt: createdAt, messages: messages);

  Future<void> pumpList(
    WidgetTester tester,
    List<Chat> chats, {
    ValueChanged<Chat>? onDelete,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryChatList(
            chats: chats,
            onOpen: (_) {},
            onDelete: onDelete ?? (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('L6b-T-GROUP: чаты группируются под Сегодня/Вчера/Ранее',
      (tester) async {
    final now = DateTime.now();
    final chats = <Chat>[
      chatAt(now, 'today'),
      chatAt(now.subtract(const Duration(days: 1)), 'yesterday'),
      chatAt(DateTime(2020, 3, 1), 'old'),
    ];

    final sections = HistoryChatList.groupChats(chats);
    expect(
      sections.map((s) => s.label).toList(),
      <String>['Сегодня', 'Вчера', 'Ранее'],
    );
    expect(sections[0].chats.single.id, 'today');
    expect(sections[1].chats.single.id, 'yesterday');
    expect(sections[2].chats.single.id, 'old');

    await pumpList(tester, chats);
    // Заголовки разделов показываются капсом (визуал меню).
    expect(find.text('СЕГОДНЯ'), findsOneWidget);
    expect(find.text('ВЧЕРА'), findsOneWidget);
    expect(find.text('РАНЕЕ'), findsOneWidget);
  });

  testWidgets('L6b-T-NO-DATE: справа под строкой чата нет текста даты',
      (tester) async {
    await pumpList(
      tester,
      <Chat>[chatAt(DateTime.now(), 'n1')],
    );
    // Подстрока со счётчиком есть, а формат даты «дд.мм чч:мм» — нет.
    expect(find.textContaining('сообщ.'), findsWidgets);
    expect(
      find.textContaining(RegExp(r'\d{2}\.\d{2}\s\d{2}:\d{2}')),
      findsNothing,
    );
  });

  testWidgets('L6b-T-ICON: у каждой строки слева иконка типа; картинка и текст различаются',
      (tester) async {
    final now = DateTime.now();
    final imgChat = Chat(
      id: 'img1',
      title: 'Картинки',
      createdAt: now,
      messages: <ChatMessage>[
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          parts: <MessagePart>[
            ImagePart(localPath: '/tmp/a.png', remoteUrl: ''),
          ],
        ),
      ],
    );
    await pumpList(tester, <Chat>[imgChat, chatAt(now, 'txt1')]);

    expect(
      tester
          .widget<Icon>(find.byKey(const Key('chat_icon_img1')))
          .icon,
      Icons.image_outlined,
    );
    expect(
      tester
          .widget<Icon>(find.byKey(const Key('chat_icon_txt1')))
          .icon,
      Icons.chat_bubble_outline,
    );
  });

  testWidgets('L6b-T-DELETE: long-press удаление убирает ровно этот чат',
      (tester) async {
    final now = DateTime.now();
    final deleted = <String>[];
    await pumpList(
      tester,
      <Chat>[chatAt(now, 'a'), chatAt(now, 'b')],
      onDelete: (c) => deleted.add(c.id),
    );
    expect(find.text('Чат a'), findsOneWidget);
    expect(find.text('Чат b'), findsOneWidget);

    // Меню по long-press → пункт удаления → подтверждение.
    await tester.longPress(find.text('Чат a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить чат'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Удалить'));
    await tester.pumpAndSettle();

    expect(deleted, <String>['a']);
  });

  testWidgets(
      'L6b-T-HIGHLIGHT + L68: «Новый чат» медная кнопка, «Галерея» плитка наверху',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HistoryDrawer(enabled: true, onOpened: () {})),
      ),
    );
    await tester.pumpAndSettle();

    // L68: две плитки-действия наверху — новый чат и галерея.
    expect(find.byType(HistoryActionTile), findsNWidgets(2));
    final Container box =
        tester.widget<Container>(find.byKey(const Key('history_action_new')));
    final d = box.decoration! as BoxDecoration;
    expect(d.color, isNotNull);
    // Заливка сплошная (медь), а не прозрачный акцент.
    expect(d.color!.toARGB32() >> 24, 255);

    // Вечер 2026-12-31 (Tedd): галерея — нейтральная карточка
    // рядом с медным «Новым чатом», не вторая медная плита; размер
    // тот же, подписи под названием нет.
    expect(find.byKey(const Key('history_action_gallery')), findsOneWidget);
    final Container galleryBox = tester
        .widget<Container>(find.byKey(const Key('history_action_gallery')));
    final gd = galleryBox.decoration! as BoxDecoration;
    expect(gd.color, isNot(d.color));
    expect(gd.border, isNotNull);
    expect(
      tester.getTopLeft(find.byKey(const Key('history_action_gallery'))).dy,
      closeTo(
          tester.getTopLeft(find.byKey(const Key('history_action_new'))).dy,
          0.01),
      reason: 'карточки в одном ряду',
    );
    expect(
      tester.getSize(find.byKey(const Key('history_action_gallery'))),
      tester.getSize(find.byKey(const Key('history_action_new'))),
    );
    expect(find.text('Сгенерированные изображения и видео'), findsNothing);
    expect(find.text('GenTech'), findsOneWidget);

    // Обычные строки чатов выделенным стилем не пользуются.
    await pumpList(tester, <Chat>[chatAt(DateTime.now(), 'plain')]);
    expect(find.byType(HistoryActionTile), findsNothing);
  });

  testWidgets(
      'L16-DRAWER-ICONS: иконки «Новый чат»/«Галерея» как у чатов, одна ось',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              HistoryActionTile(
                containerKey: const Key('history_action_new'),
                icon: Icons.add_comment_outlined,
                title: 'Новый чат',
                onTap: () {},
                accent: Colors.brown,
                muted: Colors.grey,
              ),
              Expanded(
                child: HistoryChatList(
                  chats: <Chat>[chatAt(DateTime.now(), 'axis')],
                  onOpen: (_) {},
                  onDelete: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final actionIcon = find.descendant(
      of: find.byType(HistoryActionTile),
      matching: find.byType(Icon),
    );
    final chatIcon = find.byKey(const Key('chat_icon_axis'));
    expect(tester.widget<Icon>(actionIcon).size, 24);
    expect(tester.widget<Icon>(chatIcon).size, 24);
    // Вечер 2026-12-31: карточка-действие, иконка по центру над
    // подписью (прежняя ось со строками чатов больше не нужна).
    expect(
      tester.getCenter(actionIcon).dx,
      closeTo(tester.getCenter(find.byType(HistoryActionTile)).dx, 0.01),
    );
  });
}
