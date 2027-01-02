// Copyright (c) 2026 Minkail. All rights reserved.

// L64 + L65: капсулы размышлений/поиска в поле ввода.
// 1) Капсула всегда конкретный уровень: единый список RouterAI
//    (none..max, default medium), точный список каталога Polza
//    или learned-уровни модели. «Выкл»/«По умолчанию» нет.
// 2) Геометрия: правая группа (скрепка + отправка) закреплена у
//    правого края при любой подписи размышлений; ширина капсулы
//    размышлений одна для всех уровней модели и не двигает поиск,
//    скрепку и отправку; свободное место — между группами.
//    На узком экране ряд целиком внутри поля (фикс L62 жив).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/search/search_controller.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/widgets/inputs/text_chat_input.dart';

const _reasoningKey = ValueKey('composer_reasoning_capsule');
const _searchKey = ValueKey('composer_search_capsule');

Widget _input(ActiveModelCapabilities caps) {
  return MaterialApp(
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
  );
}

ActiveModelCapabilities _caps({
  List<String> levels = const <String>[],
  bool toggle = false,
  bool nativeSearch = false,
}) {
  // toggle=true в старых сценариях = RouterAI без learned:
  // единый список целиком, default medium (L65).
  final effective = toggle
      ? const <String>[
          'none', 'minimal', 'low', 'medium', 'high', 'xhigh', 'max',
        ]
      : levels;
  return ActiveModelCapabilities(
    kind: ActiveModelKind.text,
    modelId: 'test/model',
    normalizedId: 'test/model',
    reasoning: effective.isNotEmpty,
    reasoningLevels: effective,
    reasoningDefault: toggle ? 'medium' : '',
    supportsNativeSearch: nativeSearch,
  );
}

Future<void> _pump(
  WidgetTester tester,
  ActiveModelCapabilities caps, {
  double width = 412,
}) async {
  tester.view.physicalSize = Size(width, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_input(caps));
  await tester.pumpAndSettle();
}

/// Прямоугольники ряда: капсула размышлений, поиск, скрепка, отправка.
({Rect reasoning, Rect search, Rect attach, Rect send}) _rects(
    WidgetTester tester) {
  return (
    reasoning: tester.getRect(find.byKey(_reasoningKey)),
    search: tester.getRect(find.byKey(_searchKey)),
    attach: tester.getRect(find.byIcon(Icons.attach_file)),
    send: tester.getRect(find.byIcon(Icons.send_rounded)),
  );
}

void _expectSameRow(
  ({Rect reasoning, Rect search, Rect attach, Rect send}) a,
  ({Rect reasoning, Rect search, Rect attach, Rect send}) b,
) {
  expect(b.reasoning.width, closeTo(a.reasoning.width, 0.01),
      reason: 'ширина капсулы размышлений не меняется от подписи');
  expect(b.search.left, closeTo(a.search.left, 0.01),
      reason: 'поиск не двигается от подписи размышлений');
  expect(b.search.width, closeTo(a.search.width, 0.01));
  expect(b.attach.left, closeTo(a.attach.left, 0.01),
      reason: 'скрепка закреплена справа');
  expect(b.send.left, closeTo(a.send.left, 0.01),
      reason: 'отправка закреплена справа');
  expect(b.send.right, closeTo(a.send.right, 0.01));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    selectedChatTool.value = null;
    settings.reasoningLevel = '';
    settings.searchMode = 'off';
    chatSearch.setEnabled(true);
  });
  tearDown(() {
    selectedChatTool.value = null;
    settings.reasoningLevel = '';
    settings.searchMode = 'off';
    chatSearch.setEnabled(true);
  });

  group('L64-1/L65: капсула всегда конкретный уровень', () {
    testWidgets('единый список RouterAI: Medium→High→XHigh, '
        'геометрия одна', (tester) async {
      settings.reasoningLevel = 'medium';
      await _pump(tester, _caps(toggle: true));
      expect(find.text('Medium'), findsOneWidget);
      expect(find.text('Вкл'), findsNothing);
      expect(find.text('По умолчанию'), findsNothing);
      final on = _rects(tester);
      // Правая группа у правого края поля (412 - отступы поля).
      expect(on.send.right, greaterThan(412 - 40));
      expect(on.send.right, lessThanOrEqualTo(412));

      await tester.tap(find.byKey(_reasoningKey));
      await tester.pumpAndSettle();
      expect(settings.reasoningLevel, 'high');
      expect(find.text('High'), findsOneWidget);
      expect(find.text('Выкл'), findsNothing);
      _expectSameRow(on, _rects(tester));

      await tester.tap(find.byKey(_reasoningKey));
      await tester.pumpAndSettle();
      expect(settings.reasoningLevel, 'xhigh');
      expect(find.text('XHigh'), findsOneWidget);
      _expectSameRow(on, _rects(tester));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'learned [low,high,max]: none и По умолчанию нет; '
        'Low/High/Max не двигают соседей', (tester) async {
      settings.reasoningLevel = 'low';
      await _pump(tester, _caps(levels: const ['low', 'high', 'max']));
      expect(find.text('Low'), findsOneWidget);
      expect(find.text('По умолчанию'), findsNothing);
      expect(find.text('None'), findsNothing);
      final first = _rects(tester);
      expect(first.send.right, greaterThan(412 - 40));

      for (final (value, label) in const [
        ('high', 'High'),
        ('max', 'Max'),
        ('low', 'Low'),
      ]) {
        await tester.tap(find.byKey(_reasoningKey));
        await tester.pumpAndSettle();
        expect(settings.reasoningLevel, value,
            reason: 'значение и порядок уровней как были');
        expect(find.text(label), findsOneWidget);
        _expectSameRow(first, _rects(tester));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('уровни каталога: Medium/High/Low одной ширины',
        (tester) async {
      settings.reasoningLevel = 'medium';
      await _pump(
          tester,
          _caps(levels: const [
            'none',
            'minimal',
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
          ]));
      expect(find.text('Medium'), findsOneWidget);
      final first = _rects(tester);

      for (final (value, label) in const [
        ('high', 'High'),
        ('xhigh', 'XHigh'),
        ('max', 'Max'),
        ('none', 'None'),
        ('minimal', 'Minimal'),
        ('low', 'Low'),
        ('medium', 'Medium'),
      ]) {
        await tester.tap(find.byKey(_reasoningKey));
        await tester.pumpAndSettle();
        expect(settings.reasoningLevel, value);
        expect(find.text(label), findsOneWidget);
        _expectSameRow(first, _rects(tester));
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('L64-2: поиск и узкий экран', () {
    testWidgets('поиск вкл/выкл: правая группа и поиск не двигаются',
        (tester) async {
      settings.reasoningLevel = 'high';
      settings.searchMode = 'provider';
      chatSearch.setEnabled(true);
      await _pump(tester, _caps(levels: const ['low', 'medium', 'high']));
      expect(find.text('High'), findsOneWidget);
      expect(find.text('Поиск'), findsOneWidget);
      final on = _rects(tester);

      await tester.tap(find.byKey(_searchKey));
      await tester.pumpAndSettle();
      expect(chatSearch.enabled, isFalse);
      _expectSameRow(on, _rects(tester));

      await tester.tap(find.byKey(_searchKey));
      await tester.pumpAndSettle();
      expect(chatSearch.enabled, isTrue);
      _expectSameRow(on, _rects(tester));
      expect(tester.takeException(), isNull);
    });

    testWidgets('встроенный поиск: длинная подпись, отправка внутри',
        (tester) async {
      settings.reasoningLevel = 'medium';
      await _pump(
        tester,
        _caps(levels: const ['low', 'medium', 'high'], nativeSearch: true),
        width: 360,
      );
      expect(find.text('Встроенный поиск'), findsOneWidget);
      final r = _rects(tester);
      expect(r.send.right, lessThanOrEqualTo(360));
      // Вечер 2026-12-31: длинная подпись целиком первым рядом,
      // скрепка и отправка вторым рядом справа внутри поля.
      expect(r.search.bottom, lessThanOrEqualTo(r.attach.top));
      expect(r.attach.right, lessThan(r.send.left));
      expect(tester.takeException(), isNull);
    });

    testWidgets('320: единый список не выталкивает отправку за край',
        (tester) async {
      settings.reasoningLevel = 'minimal';
      await _pump(tester, _caps(toggle: true), width: 320);
      expect(find.text('Minimal'), findsOneWidget);
      expect(find.text('По умолчанию'), findsNothing);
      final r = _rects(tester);
      expect(r.send.right, lessThanOrEqualTo(320));
      expect(r.send.left, greaterThan(0));
      expect(r.attach.right, lessThan(r.send.left));
      expect(tester.takeException(), isNull);
    });

    testWidgets('320: единый список Medium, отправка внутри поля',
        (tester) async {
      settings.reasoningLevel = 'medium';
      await _pump(tester, _caps(toggle: true), width: 320);
      expect(find.text('Medium'), findsOneWidget);
      final r = _rects(tester);
      expect(r.send.right, lessThanOrEqualTo(320));
      expect(r.attach.right, lessThan(r.send.left));
      expect(tester.takeException(), isNull);
    });
  });
}
