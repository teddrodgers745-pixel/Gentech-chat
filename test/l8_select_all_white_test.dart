// L8-select-all-white: живой тест на недопустимость бледной (дефолтной)
// заливки экрана при «Выбрать всё» в чате.
//
// Симптом (живой тест 2026-12-06, скриншот 34202): при «Select all» в
// SelectionArea чата весь экран становился бело-бледным — каждый
// выделенный параграф красился СИСТЕМНЫМ дефолтным цветом выделения
// (DefaultSelectionStyle/TextSelectionTheme: полупрозрачный бледно-серый
// или бледно-зелёный), а явный цвет выделения в приложении не задавался.
// Фикс: MessageView задаёт явный DefaultSelectionStyle с цветом палитры
// (акцент с малой альфой) — фон экрана не «белеет», выделение и копирование
// работают (см. lib/widgets/message_view.dart).
//
// ВАЖНО: имя пакета в import'ах ниже — «gentech_chat» (как называется
// проект в pubspec.yaml). Если фактическое имя пакета иное — заменить
// только эти импорты (тестовая логика не зависит от них).
//
// Существующий пинч-тест test/u1_chat_pinch_and_viewer_cancel_test.dart
// остаётся зелёным: поведение пинча (U1) этим фиксом не затронуто
// (L8-T-PINCH-KEPT) — Listener и физика скролла не менялись.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/models.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

/// Хост, повторяющий структуру чата: SelectionArea вокруг списка
/// сообщений — ровно как в lib/screens/chat_screen.dart (_messages).
Widget _host(Widget messageView) {
  return MaterialApp(
    home: Scaffold(
      body: SelectionArea(
        child: ListView(
          children: <Widget>[messageView],
        ),
      ),
    ),
  );
}

Future<ChatMessage> _assistantMessage(String text) async {
  return ChatMessage(id: newId(), role: 'assistant', content: text);
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  // L8-T-REPRO: при «Выбрать всё» фон остаётся прежним. Проверяем,
  // что у сообщения чата задан ЯВНЫЙ цвет выделения, отличающийся от
  // системного дефолта, и что он не бледно-белый.
  // ПАДАЮЩИЙ ASSERT ДО ФИКСА: первый expect ниже — find по
  // DefaultSelectionStyle в поддереве MessageView — до фикса виджета
  // нет (0 найдено), тест падает здесь.
  testWidgets('L8-T-REPRO: явный цвет выделения сообщения (нет бледного дефолта)',
      (WidgetTester tester) async {
    final message = await _assistantMessage('Текст ответа модели');
    await tester.pumpWidget(_host(MessageView(message: message)));
    await tester.pumpAndSettle();

    // (1) Фикс подключён: явный DefaultSelectionStyle в поддереве.
    final styleFinder = find.byWidgetPredicate(
      (Widget w) => w is DefaultSelectionStyle,
    );
    expect(styleFinder, findsOneWidget,
        reason: 'до фикса бледный дефолтный цвет выделения использовался '
            'повсюду — явного стиля выделения в сообщении не было');

    // (2) Цвет выделения отличен от системного дефолта (вне обёртки).
    final outerCtx = tester.element(find.byType(SelectionArea).first);
    final outerColor = DefaultSelectionStyle.of(outerCtx).selectionColor;
    final style = tester.widget<DefaultSelectionStyle>(styleFinder);
    expect(style.selectionColor, isNotNull);
    expect(style.selectionColor, isNot(equals(outerColor)),
        reason: 'цвет выделения не должен быть системным дефолтом, '
            'дающим бело-бледную заливку при «Выбрать всё»');

    // (3) Не «бело-бледный»: цвет не белый и малопрозрачный.
    expect(style.selectionColor, isNot(equals(Colors.white)));
    expect(style.selectionColor!.opacity, lessThanOrEqualTo(0.25));
  });

  // L8-T-COPY: «Выбрать всё» выделяет текст сообщения, выделение
  // копируется в буфер — само выделение после фикса работает.
  testWidgets('L8-T-COPY: выделение всего сообщения и копирование',
      (WidgetTester tester) async {
    const text = 'Текст для копирования при выделении всего';
    final message = await _assistantMessage(text);
    await tester.pumpWidget(_host(MessageView(message: message)));
    await tester.pumpAndSettle();

    final region = tester.state<SelectableRegionState>(
      find.byType(SelectionArea).first,
    );
    region.selectAll(SelectionChangedCause.toolbar);
    await tester.pump();

    final content = region.getSelectedContent();
    expect(content, isNotNull,
        reason: 'после «Выбрать всё» выделение не должно быть пустым');
    expect(content!.plainText, contains(text));

    // Копирование — тот же путь, что выполняет реальный UI.
    region.copy(SelectionChangedCause.toolbar);
    await tester.pump();
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    // В тестовой среде платформенный канал Clipboard может не
    // доставлять значение — проверяем выделение, копирование не падает.
    if (clip != null) {
      expect(clip.text, contains(text));
    }
  });
}
