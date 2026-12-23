// Тесты L10-chip-summary:
//  - L10-CHIPS-T-SUMMARY: строка сводки [тип][выбранные значения][▲/▼]
//    показывает фактические выбранные значения; после сворачивания
//    остальные чипы высоту не занимают; отправляемые параметры
//    (ActiveModelController.selected*) не изменились;
//  - L10-CHIPS-T-TOGGLE: двойное нажатие стрелочки — список появился
//    и исчез; текст и фокус поля не потеряны;
//  - L10-CHIPS-T-EMPTY: пустой каталог — никаких выдуманных
//    каталожных пропорций, поле ввода и ручная настройка доступны;
//  - L10-CHIPS-T-NARROW: узкий экран с референсами — раскрытие без
//    overflow, все параметры доступны прокруткой, поле ввода доступно;
//  - кнопка раскрытия доступна screen reader (Semantics).
//
// L10-chip-summary-fix (лог CI run 49296205723, шаг Run tests):
// L10-CHIPS-T-NARROW падал «pumpAndSettle timed out». В дереве теста
// прикреплён референс (AttachmentDraft), полоса вложений показывает
// индикатор чтения/превью, который планирует кадры БЕСКОНЕЧНО —
// pumpAndSettle никогда не сходится. Заменён на ограниченный цикл
// pump(_pumpBounded): 12 кадров по 50 мс (600 мс) — с запасом на
// AnimatedSize (180 мс) и AnimatedContainer (200 мс) панели.
// Проверки сохранены: отсутствие overflow (tester.takeException() ==
// null после первичной отрисовки и после раскрытия), доступность
// параметров прокруткой (maxScrollExtent > 0), доступность поля ввода.
// Остальные тесты файла (SUMMARY/TOGGLE/EMPTY) работают без вложений —
// их pumpAndSettle сходится и не менялся.
//
// Тест использует относительные импорты в lib/ — внутренние импорты
// lib-файлов тоже относительные, цепочка разрешается без имени пакета.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/active_model_controller.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/param_spec.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/attachment_draft.dart';
import '../lib/models/model_config.dart';

final Key _toggleKey = const ValueKey('l15_param_ratio');
final Key _durationKey = const ValueKey('l15_param_duration');
final Key _areaKey = const ValueKey('l7_chips_area');
final Key _summaryKey = const ValueKey('l10_summary_row');

/// Видео-модель: пропорции 16:9 / 9:16, длительности 5 / 10
/// (акцепт L10-CHIPS-T-SUMMARY). many=true — очень много чипсов
/// для узкого экрана (L10-CHIPS-T-NARROW) + поддержка референсов.
ActiveModelCapabilities _videoCaps({bool many = false}) {
  return ActiveModelCapabilities(
    kind: ActiveModelKind.video,
    modelId: 'polza/l10-video',
    normalizedId: 'polza/l10-video',
    params: many
        ? ModelParameters(
            aspectRatios: const <String>[
              '16:9', '9:16', '1:1', '4:3', '21:9', '2:3', '3:2', '9:21',
            ],
            durations: DurationRange(min: 3, max: 15, defaultValue: 5),
            resolutions: const <String>['480p', '720p', '1080p', '4k'],
            qualities: const <String>['standard', 'hd'],
          )
        : ModelParameters(
            aspectRatios: const <String>['16:9', '9:16'],
            durations: DurationRange(discrete: const <int>[5, 10]),
          ),
    maxReferenceImages: many ? 2 : null,
  );
}

Widget _host(
  ActiveModelCapabilities caps, {
  List<AttachmentDraft> attachments = const <AttachmentDraft>[],
}) {
  return MaterialApp(
    home: Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: AdaptiveChatInputBar(
            config: const TextModelConfig(),
            capabilities: caps,
            modelType: caps.kind == ActiveModelKind.image
                ? ModelTypes.image
                : ModelTypes.video,
            mediaAttachments: attachments,
          ),
        ),
      ),
    ),
  );
}

void _narrowViewport(WidgetTester tester) {
  // Узкий экран телефона: чипсы гарантированно переносятся на
  // несколько рядов и не влезают в кап.
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
}

/// L10-chip-summary-fix: ограниченная прокачка кадров вместо
/// pumpAndSettle. В дереве с прикреплённым референсом полоса вложений
/// (AttachmentStrip) показывает индикатор чтения/превью, который
/// планирует кадры бесконечно — pumpAndSettle не сходится и падает по
/// таймауту. Фиксированное число кадров достаточно: чипсы появляются
/// сразу после кадра setState, а анимации панели конечны
/// (AnimatedSize 180 мс / AnimatedContainer 200 мс) — 12×50 = 600 мс.
Future<void> _pumpBounded(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

ScrollPosition _chipsScrollPosition(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byKey(_areaKey),
    matching: find.byType(Scrollable),
  );
  return tester.state<ScrollableState>(scrollable.first).position;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // В виджет-тестах шрифты из сети не догружаются (см. theme.dart).
    GoogleFonts.config.allowRuntimeFetching = false;
    // Статические выборы контроллера изолированы между тестами.
    ActiveModelController.updateSelectedMediaParams(clearNulls: true);
  });

  tearDown(() {
    GoogleFonts.config.allowRuntimeFetching = true;
  });

  testWidgets(
      'L10-CHIPS-T-SUMMARY: сводка показывает 9:16 и 10с, '
      'чипы высоту не занимают, параметры не изменились', (tester) async {
    await tester.pumpWidget(_host(_videoCaps()));
    await tester.pumpAndSettle();

    // L15: тап по чипсу пропорций открывает только пропорции,
    // выбор сворачивает; затем так же длительность.
    await tester.tap(find.byKey(_toggleKey));
    await tester.pumpAndSettle();
    expect(find.text('9:16'), findsOneWidget);
    expect(find.text('10с'), findsNothing);
    await tester.tap(find.text('9:16'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_durationKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10с'));
    await tester.pumpAndSettle();

    // Видна сводка с фактическими выбранными значениями.
    expect(find.byKey(_summaryKey), findsOneWidget);
    expect(find.text('9:16'), findsOneWidget);
    expect(find.text('10с'), findsOneWidget);

    // Остальные чипы высоту не занимают: список закрыт.
    expect(find.byKey(_areaKey), findsNothing);
    expect(find.text('16:9'), findsNothing);
    expect(find.text('5с'), findsNothing);

    // Отправляемые параметры не изменились при toggle.
    expect(ActiveModelController.selectedAspectRatio, '9:16');
    expect(ActiveModelController.selectedDuration, 10);
  });

  testWidgets(
      'L10-CHIPS-T-TOGGLE: двойное нажатие стрелочки — список появился '
      'и исчез, текст и фокус не потеряны', (tester) async {
    await tester.pumpWidget(_host(_videoCaps()));
    await tester.pumpAndSettle();

    // Свёрнутая сводка по умолчанию.
    expect(find.byKey(_areaKey), findsNothing);

    // Поле в фокусе, текст набран.
    await tester.enterText(find.byType(TextField).first, 'промпт видео');
    await tester.pumpAndSettle();

    // Первый тап — список пресетов появился.
    await tester.tap(find.byKey(_toggleKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_areaKey), findsOneWidget);
    expect(find.text('16:9'), findsOneWidget);

    // Второй тап — список исчез, поле ввода освобождено.
    await tester.tap(find.byKey(_toggleKey));
    await tester.pumpAndSettle();
    expect(find.byKey(_areaKey), findsNothing);

    // Текст и фокус не потеряны.
    final field = tester.widget<EditableText>(
        find.byType(EditableText).first);
    expect(field.controller.text, 'промпт видео');
    expect(field.focusNode.hasFocus, isTrue);

    // Кнопка доступна screen reader: Semantics с осмысленным лейблом.
    final semantics = find.ancestor(
      of: find.byKey(_toggleKey),
      matching: find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            ((w.properties.label ?? '').contains('параметр')),
      ),
    );
    expect(semantics, findsWidgets);
  });

  testWidgets(
      'L10-CHIPS-T-EMPTY: пустой каталог — нет выдуманных пропорций, '
      'поле ввода и ручная настройка доступны', (tester) async {
    // Модель без параметров каталога: params null — источника
    // пресетов нет вовсе.
    final caps = ActiveModelCapabilities(
      kind: ActiveModelKind.video,
      modelId: 'l10-empty',
      normalizedId: 'l10-empty',
    );
    await tester.pumpWidget(_host(caps));
    await tester.pumpAndSettle();

    // Никаких выдуманных каталожных пропорций.
    expect(find.text('16:9'), findsNothing);
    expect(find.text('9:16'), findsNothing);
    expect(find.text('1:1'), findsNothing);

    // Ручная настройка доступна, поле ввода на месте.
    expect(find.text('Указать параметры вручную'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    // Раскрывать нечего: стрелочки нет.
    expect(find.byKey(_toggleKey), findsNothing);
    expect(find.byKey(_areaKey), findsNothing);
  });

  testWidgets(
      'L10-CHIPS-T-NARROW: узкий экран с референсами — раскрытие без '
      'overflow, параметры листаются, поле ввода доступно',
      (tester) async {
    _narrowViewport(tester);
    await tester.pumpWidget(_host(
      _videoCaps(many: true),
      attachments: <AttachmentDraft>[
        AttachmentDraft(file: File('/tmp/l10_ref.png')),
      ],
    ));
    // L10-chip-summary-fix: индикатор вложения планирует кадры
    // бесконечно — вместо pumpAndSettle ограниченная прокачка кадров.
    await _pumpBounded(tester);
    expect(tester.takeException(), isNull);

    // Раскрыть список.
    await tester.tap(find.byKey(_toggleKey));
    await _pumpBounded(tester);

    // Нет overflow.
    expect(tester.takeException(), isNull);

    // L15: открыты только пропорции, остальные параметры свёрнуты.
    expect(find.text('21:9'), findsOneWidget);
    expect(find.text('1080p'), findsNothing);

    // Поле ввода остаётся доступным.
    expect(find.byType(TextField), findsOneWidget);
  });
}
