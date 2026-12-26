// Copyright (c) 2026 Minkail. All rights reserved.

// L32 Canvas polish по живому тесту Tedd #982:
// - кнопка «Моделью» непонятна -> «Переписать», подсказка поля
//   «Что изменить? короче…» не обрезается, заголовок диффа человеческий;
// - шторка версий уходила под системную панель Android: нижние
//   действия последней версии должны быть над ней и нажимаемы;
// - поле правки больше: редактор занимает доступную высоту между
//   сегментами и панелью инструкции, клавиатура кнопку не перекрывает.
// ignore_for_file: avoid_relative_lib_imports

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/features/canvas/canvas_document.dart';
import '../lib/features/canvas/canvas_edit.dart';
import '../lib/features/canvas/canvas_screen.dart';
import '../lib/features/canvas/canvas_store.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  Future<({CanvasDocument doc, CanvasStore store})> pumpCanvas(
    WidgetTester tester, {
    CanvasEditRunner? runner,
    double bottomSystemInset = 0,
  }) async {
    tester.view.physicalSize = const Size(412, 800);
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewPadding = FakeViewPadding(bottom: bottomSystemInset);
    addTearDown(tester.view.reset);
    final store = CanvasStore(_FakeBackend());
    final doc = await store.openOrCreate(
      chatId: 'c',
      messageId: 'm',
      candidate: canvasCandidateFor(_longMarkdown())!,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: CanvasScreen(document: doc, store: store, editRunner: runner),
      ),
    );
    await tester.pump();
    return (doc: doc, store: store);
  }

  testWidgets('кнопка «Переписать» и понятная подсказка поля', (tester) async {
    await pumpCanvas(
      tester,
      runner: (req) async => const CanvasEditOutcome(text: 'НОВЫЙ ТЕКСТ'),
    );
    await tester.tap(find.text('Правка'));
    await tester.pump();

    expect(find.text('Переписать'), findsOneWidget);
    expect(find.text('Моделью'), findsNothing);
    final field = tester.widget<TextField>(
        find.byKey(const ValueKey('canvas_instruction')));
    expect(field.decoration?.hintText, 'Что изменить? короче…');
    expect(find.text('Без выделения перепишется весь документ.'),
        findsOneWidget);

    // Заголовок шторки диффа тоже человеческий.
    await tester.enterText(
        find.byKey(const ValueKey('canvas_instruction')), 'короче');
    await tester.tap(find.byKey(const ValueKey('canvas_model_button')));
    await tester.pumpAndSettle();
    expect(find.text('Переписанный документ'), findsOneWidget);
    expect(find.textContaining('моделью'), findsNothing);
  });

  testWidgets('шторка версий: откат последней версии над системной панелью',
      (tester) async {
    const inset = 48.0;
    final env = await pumpCanvas(tester, bottomSystemInset: inset);
    await env.store
        .appendVersion(env.doc, text: 'вторая версия', origin: 'Ручная правка');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('canvas_history')));
    await tester.pumpAndSettle();

    final rollback = find.byKey(const ValueKey('canvas_rollback_0'));
    expect(rollback, findsOneWidget);
    final rect = tester.getRect(rollback);
    // Действие целиком выше системной панели (800 - 48), а не под ней.
    expect(rect.bottom, lessThanOrEqualTo(800 - inset));
    expect(rect.top, greaterThan(0));

    await tester.tap(rollback);
    await tester.pumpAndSettle();
    expect(env.doc.versions.length, 3);
    expect(env.doc.text, contains('План запуска'));
  });

  testWidgets('редактор занимает высоту, клавиатура кнопку не перекрывает',
      (tester) async {
    await pumpCanvas(
      tester,
      runner: (req) async => const CanvasEditOutcome(text: 'НОВЫЙ ТЕКСТ'),
      bottomSystemInset: 48,
    );
    await tester.tap(find.text('Правка'));
    await tester.pump();

    final editor = find.byKey(const ValueKey('canvas_md_document'));
    final size = tester.getSize(editor);
    // До L32 при экране 412x800 и системной панели 48 редактор был
    // около 546 в высоту и 380 в ширину; теперь заметно больше.
    expect(size.height, greaterThan(560));
    expect(size.width, greaterThan(388));

    // Клавиатура 300: поле сжимается, кнопка «Переписать» над ней.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    final button = find.byKey(const ValueKey('canvas_model_button'));
    expect(button, findsOneWidget);
    expect(tester.getRect(button).bottom, lessThanOrEqualTo(800 - 300));
    expect(tester.getSize(editor).height, lessThan(size.height));
    expect(tester.getSize(editor).height, greaterThan(200));
  });
}
