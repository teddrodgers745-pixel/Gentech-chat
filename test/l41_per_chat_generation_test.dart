// Copyright (c) 2026 Minkail. All rights reserved.

// L41 (живые тесты Tedd на #1027, 2026-12-26):
// - генерация не блокирует переход в другой чат и создание
//   нового, в списке чатов виден индикатор генерации;
// - сворачивание в фон не даёт карточку «Проблема с сетью»:
//   прерванный ответ показывает частичный текст и «Продолжить»;
// - меню Canvas ещё уже и вертикальнее (224dp), просмотрщик
//   не тронут; кнопка принятия фрагментов одной строкой;
// - PDF как первый вариант: служебная преамбула модели
//   срезается, заголовок и имя файла — из H1.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/export_menu.dart';
import 'package:gentech_chat/models/chat.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/screens/chat_screen.dart';
import 'package:gentech_chat/screens/history_drawer.dart';
import 'package:gentech_chat/widgets/message_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L41-PREAMBLE: преамбула модели и заголовок из H1', () {
    const answer = 'Готовый файл я приложить не могу, поэтому ниже — '
        'текст примерно на 2500 токенов, свёрстанный под PDF: с '
        'заголовками и списком источников. Скопируйте его в Word, '
        'Google Docs или любой Markdown-редактор и сохраните как PDF.\n\n'
        '# CRISPR сегодня: от «генетических ножниц» к медицине\n\n'
        '## Введение\n\nЗа последние десять лет CRISPR прошёл путь '
        'от лабораторного инструмента до зарегистрированных лекарств.';

    test('преамбула срезана, документ начинается с H1', () {
      final stripped = stripModelFilePreamble(answer);
      expect(stripped, startsWith('# CRISPR сегодня'));
      expect(stripped, isNot(contains('приложить не могу')));
    });

    test('кандидат Canvas: заголовок и slug из H1, не из преамбулы', () {
      final candidate = canvasCandidateFor(answer, force: true);
      expect(candidate, isNotNull);
      expect(candidate!.title, contains('CRISPR сегодня'));
      expect(candidate.text, startsWith('# CRISPR сегодня'));
      final name = canvasExportFileName(
          candidate.title, CanvasDocType.markdown, '');
      expect(name, startsWith('crispr-segodnya'));
      expect(name, isNot(contains('gotovyy')));
    });

    test('обычный текст не срезается', () {
      const normal = 'Готовый файл лежит в папке загрузок, '
          'проверьте его перед отправкой коллегам.\n\n# Отчёт\n\nТекст.';
      expect(stripModelFilePreamble(normal), normal);
      const doubt = 'Я не могу приложить усилия к этой задаче '
          'сегодня, давайте завтра.\n\n# План\n\nТекст.';
      expect(stripModelFilePreamble(doubt), doubt);
    });

    test('заголовок предпочитает H1 первой строке', () {
      final title = canvasTitleFor(CanvasDocType.markdown, '',
          'Служебная строка перед документом.\n\n# Настоящий заголовок\n\nТекст.');
      expect(title, 'Настоящий заголовок');
    });
  });

  testWidgets('L41-HISTORY: индикатор генерации в списке чатов',
      (tester) async {
    final busy = Chat(id: 'busy', title: 'Длинный ответ');
    final idle = Chat(id: 'idle', title: 'Обычный чат');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryChatList(
            chats: [busy, idle],
            generatingChatIds: const {'busy'},
            onOpen: (_) {},
            onDelete: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('chat_generating_busy')),
        findsOneWidget);
    expect(find.text('Идёт генерация…'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_generating_idle')),
        findsNothing);
    // Строка чата с генерацией нажимается: навигация свободна.
    await tester.tap(find.text('Длинный ответ'));
    await tester.pump();
  });

  testWidgets(
      'L41-INTERRUPTED: частичный текст и «Продолжить», '
      'без карточки «Проблема с сетью»', (tester) async {
    var continued = false;
    final msg = ChatMessage(
      id: 'l41-int',
      role: 'assistant',
      content: 'Частичный ответ, который успел прийти до сворачивания.',
      errorCode: 'interrupted',
      errorText: 'Ответ прервался, пока приложение было свёрнуто. '
          'Частичный текст сохранён; «Продолжить» отправит запрос заново.',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(
              message: msg,
              onRegenerate: () => continued = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Частичный ответ'), findsWidgets);
    expect(find.byKey(const ValueKey('message_interrupted')),
        findsOneWidget);
    expect(find.text('Проблема с сетью'), findsNothing);
    await tester.tap(
        find.byKey(const ValueKey('message_interrupted_continue')));
    await tester.pump();
    expect(continued, isTrue);
  });

  testWidgets('L41-MENU: меню Canvas 224dp у правой стенки, Markdown целиком',
      (tester) async {
    final anchor = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            actions: [
              IconButton(
                key: anchor,
                icon: const Icon(Icons.share_outlined),
                onPressed: () {},
              ),
            ],
          ),
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showExportDropdownMenu(
                  context,
                  anchorKey: anchor,
                  formats: const ['md', 'pdf', 'txt'],
                  selectedFormat: 'md',
                  labelFor: (f) =>
                      f == 'md' ? 'Markdown' : f.toUpperCase(),
                  onFormatChanged: (_) {},
                  keyPrefix: 'canvas',
                  menuWidth: 224,
                ),
                child: const Text('Меню'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Меню'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final menu = find.byKey(const ValueKey('canvas_menu'));
    expect(menu, findsOneWidget);
    final rect = tester.getRect(menu);
    expect(rect.width, closeTo(224, 1));
    // Правый край вплотную к правой стенке экрана 800dp.
    expect(800 - rect.right, lessThanOrEqualTo(8));
    expect(find.text('Markdown'), findsOneWidget);
    expect(find.text('Поделиться'), findsOneWidget);
    expect(find.text('Сохранить'), findsOneWidget);
  });

  testWidgets(
      'L41-NAV: новый чат и история доступны, черновик не перетекает',
      (tester) async {
    store.chats.clear();
    store.current = null;
    final first = store.createChat();
    first.title = 'Первый чат';
    first.messages.add(ChatMessage(
        id: newId(), role: 'user', content: 'Вопрос первого чата'));
    final second = Chat(id: 'l41-second', title: 'Второй чат');
    second.messages.add(ChatMessage(
        id: newId(), role: 'user', content: 'Вопрос второго чата'));
    store.chats.add(second);
    store.current = first;

    await tester.pumpWidget(KeyedSubtree(
      key: UniqueKey(),
      child: const MaterialApp(home: ChatScreen()),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Кнопка нового чата активна.
    final newChatBtn = find.ancestor(
        of: find.byTooltip('Новый чат'), matching: find.byType(IconButton));
    expect(newChatBtn, findsOneWidget);
    expect(tester.widget<IconButton>(newChatBtn).onPressed, isNotNull);

    // Черновик первого чата не уезжает во второй.
    await tester.enterText(find.byType(TextField).first, 'черновик первого');
    await tester.pump();
    await tester.tap(find.byTooltip('История чатов'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Второй чат'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('черновик первого'), findsNothing);

    // Возврат в первый — черновик на месте.
    await tester.tap(find.byTooltip('История чатов'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Первый чат'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('черновик первого'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });
}
