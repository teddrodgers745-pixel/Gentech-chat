// Copyright (c) 2026 Minkail. All rights reserved.

// L30 Canvas v1 (Tedd выбрал следующим срезом поверх agent #975):
// - вход: длинный ответ, кодовый блок и HTML открываются документом,
//   короткие ответы в Canvas не тащатся;
// - экран: просмотр/правка, ручная правка создаёт версию;
// - правка моделью: выделение + инструкция, превью, принятие и
//   отклонение, отказ при несовпадении фрагмента;
// - версии: хранилище переживает «перезапуск» (новый CanvasStore
//   поверх того же backend), откат, лимит версий, повторное открытие
//   того же ответа не плодит дубли;
// - экспортное имя файла по типу и языку.
// Живая модель в CI не зовётся: editRunner подменяется фейком.
// ignore_for_file: avoid_relative_lib_imports

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/features/canvas/canvas_document.dart';
import '../lib/features/canvas/canvas_edit.dart';
import '../lib/features/canvas/canvas_screen.dart';
import '../lib/features/canvas/canvas_store.dart';
import '../lib/models/chat_message.dart';
import '../lib/widgets/message_view.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

String _longMarkdown() {
  final buf = StringBuffer('# План запуска\n\n');
  for (var i = 0; i < 12; i++) {
    buf.writeln(
        'Абзац $i: содержательный текст про запуск, сроки и ответственных, '
        'чтобы ответ был достаточно длинным для Canvas.');
  }
  return buf.toString();
}

CanvasCandidate _candidate() => canvasCandidateFor(_longMarkdown())!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L30-CANDIDATE: тип и заголовок документа', () {
    test('короткий ответ в Canvas не открывается', () {
      expect(canvasCandidateFor('Короткий ответ.'), isNull);
      expect(canvasCandidateFor(''), isNull);
      expect(canvasCandidateFor('```dart\nvoid main() {}\n```'), isNull);
    });

    test('длинный ответ — markdown, заголовок из первого заголовка', () {
      final c = _candidate();
      expect(c.type, CanvasDocType.markdown);
      expect(c.title, 'План запуска');
      expect(c.text, contains('Абзац 11'));
    });

    test('кодовый блок — код с языком, ограждение снято', () {
      final code = List<String>.generate(
          10, (i) => 'final value$i = compute($i); // строка $i').join('\n');
      final c = canvasCandidateFor('Вот код:\n\n```dart\n$code\n```')!;
      expect(c.type, CanvasDocType.code);
      expect(c.language, 'dart');
      expect(c.text, code);
      expect(c.text, isNot(contains('```')));
    });

    test('HTML в ограждении и сырой HTML — тип html, заголовок из title',
        () {
      const html = '<!DOCTYPE html><html><head><title>Игра</title></head>'
          '<body><h1>Привет</h1><script>console.log(1)</script></body></html>';
      final fenced = canvasCandidateFor('```html\n$html\n```')!;
      expect(fenced.type, CanvasDocType.html);
      expect(fenced.title, 'Игра');
      final raw = canvasCandidateFor(html)!;
      expect(raw.type, CanvasDocType.html);
      expect(raw.title, 'Игра');
    });

    test('файловый блок name=index.html — HTML с именем файла', () {
      final body = List<String>.generate(
              10, (i) => '<p>строка $i с некоторым текстом страницы</p>')
          .join('\n');
      final c = canvasCandidateFor(
          '```html name=index.html\n<html><body>\n$body\n</body></html>\n```')!;
      expect(c.type, CanvasDocType.html);
      expect(c.title, 'index.html');
    });

    test('длинный ответ с кодом внутри остаётся markdown целиком', () {
      final text = '${_longMarkdown()}\n```dart\nvoid main() {}\n```\n';
      final c = canvasCandidateFor(text)!;
      expect(c.type, CanvasDocType.markdown);
      expect(c.text, contains('```dart'));
    });
  });

  group('L30-EXPORT: имя файла', () {
    test('расширение по типу и языку, слаг заголовка', () {
      expect(
        canvasExportFileName('План запуска', CanvasDocType.markdown, ''),
        'plan-zapuska.md',
      );
      expect(
        canvasExportFileName('Игра', CanvasDocType.html, 'html'),
        'igra.html',
      );
      expect(
        canvasExportFileName('index.html', CanvasDocType.html, 'html'),
        'index.html',
      );
      expect(
        canvasExportFileName('Код · dart', CanvasDocType.code, 'dart'),
        'kod-dart.dart',
      );
      expect(
        canvasExportFileName('', CanvasDocType.code, 'python'),
        'canvas-document.py',
      );
      expect(
        canvasExportFileName('a/b:c', CanvasDocType.code, 'unknownlang'),
        'a-b-c.txt',
      );
    });
  });

  group('L30-REPLACE: замена фрагмента', () {
    test('совпавший фрагмент заменяется по офсетам', () {
      final r = replaceCanvasFragment(
        currentText: 'один два три',
        start: 5,
        end: 8,
        fragment: 'два',
        replacement: 'ДВА',
      );
      expect(r, isA<CanvasReplaceOk>());
      expect((r as CanvasReplaceOk).text, 'один ДВА три');
    });

    test('изменившийся документ — отказ, а не слепая замена', () {
      final r = replaceCanvasFragment(
        currentText: 'один совсем другой текст',
        start: 5,
        end: 8,
        fragment: 'два',
        replacement: 'ДВА',
      );
      expect(r, isA<CanvasReplaceMismatch>());
    });

    test('обёртка ``` снимается, содержимое с блоками не трогается', () {
      expect(stripWrappingFence('```dart\nvoid main() {}\n```'),
          'void main() {}');
      const withInner = 'текст\n```\nкод\n```\nещё текст';
      expect(stripWrappingFence(withInner), withInner);
    });

    test('дифф показывает убранные и добавленные строки', () {
      final d = canvasLineDiff('а\nб\nв', 'а\nБ\nв');
      expect(d.removed, ['б']);
      expect(d.added, ['Б']);
    });
  });

  group('L30-STORE: версии и хранение', () {
    test('повторное открытие того же ответа — тот же документ', () async {
      final backend = _FakeBackend();
      final store = CanvasStore(backend);
      final first = await store.openOrCreate(
          chatId: 'chat1', messageId: 'msg1', candidate: _candidate());
      await store.appendVersion(first,
          text: '${first.text}\nПравка.', origin: 'Ручная правка');
      final second = await store.openOrCreate(
          chatId: 'chat1', messageId: 'msg1', candidate: _candidate());
      expect(second.id, first.id);
      expect(second.versions.length, 2);
      expect(second.text, contains('Правка.'));
    });

    test('перезапуск: новый store поверх того же backend видит версии',
        () async {
      final backend = _FakeBackend();
      final store = CanvasStore(backend);
      final doc = await store.openOrCreate(
          chatId: 'c', messageId: 'm', candidate: _candidate());
      await store.appendVersion(doc, text: 'вторая версия', origin: 'Модель: короче');
      final reopened = await CanvasStore(backend).load(doc.id);
      expect(reopened, isNotNull);
      expect(reopened!.versions.length, 2);
      expect(reopened.text, 'вторая версия');
      expect(reopened.versions.last.origin, 'Модель: короче');
    });

    test('откат создаёт новую версию с текстом целевой', () async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
          chatId: 'c', messageId: 'm', candidate: _candidate());
      final original = doc.text;
      await store.appendVersion(doc, text: 'изменено', origin: 'Ручная правка');
      expect(await store.rollbackTo(doc, 0), isTrue);
      expect(doc.text, original);
      expect(doc.versions.length, 3);
      expect(doc.versions.last.origin, startsWith('Откат к версии от'));
      // Откат к текущей версии ничего не плодит.
      expect(await store.rollbackTo(doc, doc.versions.length - 1), isFalse);
    });

    test('одинаковый текст версии не плодит, лимит версий режет старые',
        () async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
          chatId: 'c', messageId: 'm', candidate: _candidate());
      expect(
          await store.appendVersion(doc, text: doc.text, origin: 'Ручная правка'),
          isFalse);
      for (var i = 0; i < kCanvasMaxVersions + 5; i++) {
        await store.appendVersion(doc, text: 'версия $i', origin: 'Ручная правка');
      }
      expect(doc.versions.length, kCanvasMaxVersions);
      expect(doc.text, 'версия ${kCanvasMaxVersions + 4}');
    });

    test('слишком большой документ отклоняется, хранилище цело', () async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
          chatId: 'c', messageId: 'm', candidate: _candidate());
      final before = doc.text;
      await expectLater(
        store.appendVersion(doc,
            text: 'x' * (kCanvasMaxChars + 1), origin: 'Ручная правка'),
        throwsA(isA<CanvasTooLargeException>()),
      );
      expect(doc.text, before);
    });
  });

  group('L30-SCREEN: экран Canvas', () {
    Future<({CanvasDocument doc, CanvasStore store})> pumpCanvas(
      WidgetTester tester, {
      CanvasEditRunner? runner,
    }) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
          chatId: 'c', messageId: 'm', candidate: _candidate());
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(document: doc, store: store, editRunner: runner),
        ),
      );
      await tester.pump();
      return (doc: doc, store: store);
    }

    testWidgets('просмотр показывает документ, правка сохраняет версию',
        (tester) async {
      final env = await pumpCanvas(tester);
      expect(find.text('План запуска', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('canvas_editor')), findsNothing);

      await tester.tap(find.text('Правка'));
      await tester.pump();
      // L48: правка документом нажатием на абзац, исходника нет.
      expect(find.byKey(const ValueKey('canvas_md_document')),
          findsOneWidget);
      expect(find.text('Исходник'), findsNothing);
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_1')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          'Новый короткий текст.');
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_save')));
      await tester.pump();
      expect(env.doc.versions.length, 2);
      expect(env.doc.text, contains('Новый короткий текст'));
      expect(env.doc.versions.last.origin, 'Ручная правка');

      await tester.tap(find.text('Просмотр'));
      await tester.pump();
      expect(find.text('Новый короткий текст.', findRichText: true),
          findsWidgets);
    });

    testWidgets('правка фрагмента моделью: превью, принятие, версия',
        (tester) async {
      CanvasEditRequest? seen;
      final env = await pumpCanvas(
        tester,
        runner: (req) async {
          seen = req;
          return const CanvasEditOutcome(
              text: 'ЖЁСТКИЙ ФРАГМЕНТ', costLabel: '≈ 0,10 ₽ · 100 ток.');
        },
      );
      await tester.tap(find.text('Правка'));
      await tester.pump();
      // L48: блок целиком в фрагменты из редактора блока.
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_1')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_fragment')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_instruction')), 'жёстче');
      await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
      await tester.pumpAndSettle();

      expect(seen, isNotNull);
      expect(seen!.fragment, contains('Абзац 0'));
      expect(find.byKey(const ValueKey('canvas_accept')), findsOneWidget);
      expect(find.textContaining('0,10 ₽'), findsWidgets);
      // До принятия документ не изменён.
      expect(env.doc.text, isNot(contains('ЖЁСТКИЙ ФРАГМЕНТ')));

      await tester.tap(find.byKey(const ValueKey('canvas_accept')));
      await tester.pumpAndSettle();
      expect(env.doc.text, contains('ЖЁСТКИЙ ФРАГМЕНТ'));
      expect(env.doc.versions.last.origin, 'Правка: жёстче');
      expect(env.doc.text, contains('ЖЁСТКИЙ ФРАГМЕНТ'));
    });

    testWidgets('отклонение правки модели документ не трогает',
        (tester) async {
      final env = await pumpCanvas(
        tester,
        runner: (req) async =>
            const CanvasEditOutcome(text: 'ПОЛНАЯ ЗАМЕНА'),
      );
      final before = env.doc.text;
      await tester.tap(find.text('Правка'));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_instruction')), 'перепиши всё');
      await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('canvas_reject')));
      await tester.pumpAndSettle();
      expect(env.doc.text, before);
      expect(env.doc.versions.length, 1);
    });

    testWidgets('фрагмент устарел после правки — честный отказ',
        (tester) async {
      final env = await pumpCanvas(
        tester,
        runner: (req) async =>
            const CanvasEditOutcome(text: 'ЗАМЕНА МОДЕЛИ'),
      );
      await tester.tap(find.text('Правка'));
      await tester.pump();
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_1')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_fragment')));
      await tester.pumpAndSettle();
      // Правка заголовка сдвигает офсеты фрагмента: применение
      // должно честно отказать, а не писать по старым местам.
      await tester.tap(
          find.byKey(const ValueKey('canvas_md_doc_block_0')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_block_sheet_field')),
          '# Совсем другой заголовок документа');
      await tester.tap(
          find.byKey(const ValueKey('canvas_block_sheet_save')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_instruction')), 'жёстче');
      await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('canvas_accept')));
      await tester.pumpAndSettle();
      expect(env.doc.text, isNot(contains('ЗАМЕНА МОДЕЛИ')));
      expect(find.textContaining('не совпадает'), findsWidgets);
    });

    testWidgets('ошибка модели документ не трогает', (tester) async {
      final env = await pumpCanvas(
        tester,
        runner: (req) async => throw Exception('503 провайдера'),
      );
      final before = env.doc.text;
      await tester.tap(find.text('Правка'));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('canvas_instruction')), 'короче');
      await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
      await tester.pumpAndSettle();
      expect(env.doc.text, before);
      expect(env.doc.versions.length, 1);
      expect(find.textContaining('не смогла'), findsWidgets);
    });
  });

  group('L30-ENTRY: кнопка в действиях сообщения', () {
    testWidgets('длинный ответ показывает «В Canvas», короткий нет',
        (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  MessageView(
                    message: ChatMessage(
                        id: 'long', role: 'assistant', content: _longMarkdown()),
                    onOpenCanvas: () => opened++,
                  ),
                  MessageView(
                    message: ChatMessage(
                        id: 'short', role: 'assistant', content: 'Коротко.'),
                    onOpenCanvas: () => opened++,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('canvas_open')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('canvas_open')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('canvas_open')));
      await tester.pump();
      expect(opened, 1);
    });
  });
}
