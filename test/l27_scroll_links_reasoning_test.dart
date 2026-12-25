// Copyright (c) 2026 Minkail. All rights reserved.

// L27 (живой тест #960, просьбы Tedd):
// - кнопка «Вниз»: полупрозрачная пилюля внизу по центру, появляется
//   при прокрутке не у нижнего края и прячется сама;
// - копирование размышлений кнопкой в блоке «Размышления»;
// - ссылки в ответе открываются: markdown-ссылка, голый URL,
//   числовая цитата [2] через источники аннотаций, чип источника.
//   Раньше у MarkdownBody не было onTapLink — ссылки были мёртвыми.
// ignore_for_file: avoid_relative_lib_imports

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/app_state.dart';
import '../lib/core/models/message_part.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/chat_screen.dart';
import '../lib/widgets/message_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  final opened = <String>[];

  setUp(() {
    opened.clear();
    debugExternalUrlOpener = (url) async => opened.add(url);
  });
  tearDown(() => debugExternalUrlOpener = null);

  test('L27-CITATION-LINKIFY: [2] связывается со вторым источником', () {
    expect(
      linkifyNumericCitations(
        'факт [2] и уже ссылка [1](https://a.ru) и вне диапазона [9]',
        const ['https://one.ru', 'https://two.ru/x'],
      ),
      'факт [2](<https://two.ru/x>) и уже ссылка [1](https://a.ru) '
      'и вне диапазона [9]',
    );
    expect(linkifyNumericCitations('факт [1]', const []), 'факт [1]');
  });

  Future<void> pumpMarkdown(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );
    await tester.pump();
  }

  testWidgets('L27-MD-LINK: тап по markdown-ссылке открывает URL',
      (tester) async {
    await pumpMarkdown(
      tester,
      const RichMarkdown('[статью](https://example.com/a)'),
    );
    await tester.tap(find.text('статью', findRichText: true));
    await tester.pump();
    expect(opened, ['https://example.com/a']);
  });

  testWidgets('L27-BARE-URL: тап по голому URL открывает его',
      (tester) async {
    await pumpMarkdown(
      tester,
      const RichMarkdown('https://example.org/b'),
    );
    await tester.tap(find.text('https://example.org/b', findRichText: true));
    await tester.pump();
    expect(opened, ['https://example.org/b']);
  });

  testWidgets('L27-CITATION-TAP: цитата [2] открывает второй источник',
      (tester) async {
    await pumpMarkdown(
      tester,
      const RichMarkdown(
        '[2]',
        citationUrls: ['https://one.ru', 'https://two.ru/x'],
      ),
    );
    await tester.tap(find.text('2', findRichText: true));
    await tester.pump();
    expect(opened, ['https://two.ru/x']);
  });

  testWidgets('L27-SOURCE-CHIP: чип источника открывает URL', (tester) async {
    final msg = ChatMessage(
      id: 'l27-src',
      role: 'assistant',
      content: 'Ответ',
      parts: const <MessagePart>[
        TextPart('', sources: <String>['https://rg.ru/a']),
      ],
    );
    await pumpMarkdown(tester, MessageView(message: msg));
    await tester.tap(find.byKey(const ValueKey('l14_sources_toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('rg.ru'));
    await tester.pump();
    expect(opened, ['https://rg.ru/a']);
  });

  testWidgets('L27-REASONING-COPY: кнопка копирует размышления',
      (tester) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final msg = ChatMessage(
      id: 'l27-reason',
      role: 'assistant',
      content: 'Ответ',
      reasoning: 'думаю про метформин и TAME',
    );
    await pumpMarkdown(tester, MessageView(message: msg));
    await tester.tap(find.byKey(const ValueKey('l27_reasoning_copy')));
    await tester.pump();
    expect(clipboard, 'думаю про метформин и TAME');
    expect(find.text('Размышления скопированы'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets(
      'L27-SCROLL-BTN: пилюля по центру появляется при прокрутке '
      'и прячется сама', (tester) async {
    store.chats.clear();
    store.current = null;
    final chat = store.createChat();
    for (int i = 0; i < 30; i++) {
      chat.messages.add(ChatMessage(
        id: newId(),
        role: i.isEven ? 'user' : 'assistant',
        content: 'Сообщение ${i + 1}: ${'проверочный текст ' * 8}',
      ));
    }
    await tester.pumpWidget(KeyedSubtree(
      key: UniqueKey(),
      child: const MaterialApp(home: ChatScreen()),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final btn = find.byKey(const ValueKey('l27_scroll_to_bottom'));
    expect(btn, findsOneWidget);
    double opacity() => tester.widget<AnimatedOpacity>(btn).opacity;
    // У нижнего края кнопка скрыта.
    expect(opacity(), 0);

    final list = find
        .ancestor(of: find.byType(MessageView), matching: find.byType(ListView))
        .first;
    // Палец вниз — список уходит вверх, пользователь не у дна.
    await tester.timedDrag(list, const Offset(0, 350), const Duration(milliseconds: 600));
    await tester.pump();
    expect(opacity(), 1);
    // L40 (Tedd): стрелка снова внизу по центру как была, а не
    // справа; пилюля чуть вертикальнее (выше, чем шире).
    final center = tester.getCenter(btn);
    expect(center.dx, closeTo(400, 30));
    final pillSize = tester.getSize(btn);
    expect(pillSize.height, greaterThan(pillSize.width));
    // Список заканчивается над композером, пилюля у его нижнего края.
    expect(center.dy, greaterThan(400));

    // Сама прячется после паузы.
    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump(const Duration(milliseconds: 250));
    expect(opacity(), 0);

    // Снова прокрутка — снова видна; тап уводит вниз и прячет.
    await tester.timedDrag(list, const Offset(0, 200), const Duration(milliseconds: 500));
    await tester.pump();
    expect(opacity(), 1);
    final scrollable = find
        .ancestor(
            of: find.byType(MessageView), matching: find.byType(Scrollable))
        .first;
    final beforeTap =
        tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.tap(
      find.descendant(of: btn, matching: find.byType(InkWell)),
    );
    // Анимация 300 мс: прокачиваем кадрами, а не одним прыжком часов.
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(opacity(), 0);
    final pos = tester.state<ScrollableState>(scrollable);
    expect(pos.position.pixels, greaterThan(beforeTap));
    expect(
      pos.position.pixels,
      closeTo(pos.position.maxScrollExtent, 80),
    );
    // L40: листание вверх по истории (палец вниз, список уходит
    // к началу) показывает такую же стрелку по центру сверху;
    // тап — в начало.
    await tester.timedDrag(list, const Offset(0, 500), const Duration(milliseconds: 700));
    await tester.pump();
    final upBtn = find.byKey(const ValueKey('l40_scroll_to_top'));
    expect(upBtn, findsOneWidget);
    expect(tester.widget<AnimatedOpacity>(upBtn).opacity, 1);
    expect(tester.getCenter(upBtn).dx, closeTo(400, 30));
    expect(tester.getCenter(upBtn).dy, lessThan(200));
    await tester.tap(
      find.descendant(of: upBtn, matching: find.byType(InkWell)),
    );
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.widget<AnimatedOpacity>(upBtn).opacity, 0);
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      closeTo(0, 1),
    );
    // Дожидаемся таймеров, чтобы тест не оставил pending timer.
    await tester.pump(const Duration(seconds: 2));
  });
}
