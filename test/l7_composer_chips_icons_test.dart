// Тесты L7-composer-chips-icons:
//  - L7-T-CAP: при многих чипсах высота панели не превышает кап
//    (kPanelMaxHeight), область чипсов ограничена (kChipsMaxHeight) и
//    прокручивается вертикально внутри панели;
//  - L7-T-TYPING: при наборе текста (фокус поля, клавиатура открыта)
//    панель сворачивается сильнее (область чипсов <= kChipsCollapsedHeight),
//    прокрутка чипсов НЕ снимает фокус (клавиатура остаётся открытой);
//    A2-12-chips-typing-rows: свёрнутая область — минимум 2 полных
//    ряда чипсов (>= 64), а не узкая полоска в один ряд;
//  - L7-T-ICONS: значки в чипсах больше прежних (L10: 19, было 14),
//    иконка заголовка «Видео» больше прежних (L10: 20, было 15),
//    иконка в кружке pending-карточки = 24 (было 18).
//
// L10-chip-summary: полный список пресетов по умолчанию свёрнут в
// строку сводки — перед проверками капа/иконок список раскрывается
// стрелочкой (ValueKey('l10_chips_toggle')).
//
// Тест использует относительные импорты в lib/ — внутренние импорты
// lib-файлов тоже относительные, цепочка разрешается без имени пакета.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/model_type_override_store.dart' show ModelTypes;
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/message_part.dart';
import '../lib/core/models/param_spec.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/chat_message.dart';
import '../lib/models/model_config.dart';
import '../lib/widgets/message_view.dart';

final Key _panelKey = const ValueKey('l7_composer_panel');
final Key _areaKey = const ValueKey('l7_chips_area');
final Key _scrollKey = const ValueKey('l7_chips_scroll');
final Key _toggleKey = const ValueKey('l10_chips_toggle');

/// Видео-модель с ОЧЕНЬ многими чипсами (пропорции + длительности +
/// разрешения + качества) — как Seedance/видео-модели каталога.
///
/// L7-composer-chips-icons-heal1 (лог CI run 47947850363, шаг 9 Analyze
/// Code, error 35:10 missing_required_argument): конструктор
/// ActiveModelCapabilities требует именованный `normalizedId` — его же
/// читает AdaptiveChatInputBar (_loadOverrideForCurrentModel,
/// didUpdateWidget). Добавлен со значением modelId этого хелпера;
/// проверяемое поведение тестов не менялось.
ActiveModelCapabilities _videoCapsWithManyChips() {
  return ActiveModelCapabilities(
    kind: ActiveModelKind.video,
    modelId: 'polza/test-video-model',
    normalizedId: 'polza/test-video-model',
    params: ModelParameters(
      aspectRatios: const <String>[
        '16:9', '9:16', '1:1', '4:3', '3:4', '21:9', '2:3', '3:2',
      ],
      durations: DurationRange(min: 3, max: 15, defaultValue: 5),
      resolutions: const <String>['480p', '720p', '1080p', '1440p', '4k'],
      qualities: const <String>['standard', 'hd', 'ultra'],
    ),
  );
}

Widget _barHost(ActiveModelCapabilities caps) {
  return MaterialApp(
    home: Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: AdaptiveChatInputBar(
            config: const TextModelConfig(),
            capabilities: caps,
            modelType: ModelTypes.video,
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

/// L10-chip-summary: список пресетов свёрнут в строку сводки —
/// раскрываем стрелочкой перед проверками области чипсов.
Future<void> _expandChips(WidgetTester tester) async {
  await tester.tap(find.byKey(_toggleKey));
  await tester.pumpAndSettle();
}

double _areaHeight(WidgetTester tester) =>
    tester.getSize(find.byKey(_areaKey)).height;

double _panelHeight(WidgetTester tester) =>
    tester.getSize(find.byKey(_panelKey)).height;

ScrollPosition _chipsScrollPosition(WidgetTester tester) {
  final scrollable = find.descendant(
    of: find.byKey(_scrollKey),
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
  });

  tearDown(() {
    GoogleFonts.config.allowRuntimeFetching = true;
  });

  testWidgets('L7-T-CAP: кап высоты панели, лишние чипсы листаются',
      (tester) async {
    _narrowViewport(tester);
    await tester.pumpWidget(_barHost(_videoCapsWithManyChips()));
    await tester.pumpAndSettle();

    // L10: полный список пресетов свёрнут — раскрываем.
    await _expandChips(tester);

    // Панель (поле + чипсы + кнопки) не выше капа.
    expect(
      _panelHeight(tester),
      lessThanOrEqualTo(AdaptiveChatInputBar.kPanelMaxHeight),
    );

    // Область чипсов зажата капом, несмотря на множество чипсов.
    expect(
      _areaHeight(tester),
      lessThanOrEqualTo(AdaptiveChatInputBar.kChipsMaxHeight),
    );

    // Внутри области чипсы реально прокручиваются (контент выше капа).
    expect(_chipsScrollPosition(tester).maxScrollExtent, greaterThan(0));
  });

  testWidgets('L7-T-TYPING: при наборе панель сворачивается, '
      'клавиатура остаётся, чипсы листаются', (tester) async {
    _narrowViewport(tester);
    await tester.pumpWidget(_barHost(_videoCapsWithManyChips()));
    await tester.pumpAndSettle();

    // L10: список пресетов свёрнут — раскрываем.
    await _expandChips(tester);

    final beforeArea = _areaHeight(tester);
    final beforePanel = _panelHeight(tester);

    // Печатаем текст: фокус поля => клавиатура «открыта».
    await tester.enterText(find.byType(TextField).first, 'промпт видео');
    await tester.pump(const Duration(milliseconds: 250));

    final afterArea = _areaHeight(tester);
    expect(afterArea, lessThan(beforeArea));
    expect(
      afterArea,
      lessThanOrEqualTo(AdaptiveChatInputBar.kChipsCollapsedHeight + 0.001),
    );

    // A2-12-T-ROWS: свёрнутая область — НЕ узкая полоска в один ряд,
    // а минимум 2 полных ряда чипсов (>= 64): 76 = 2 ряда + край
    // третьего (подсказка скролла). Панель при этом не выше капа.
    expect(afterArea, greaterThanOrEqualTo(64));
    expect(
      _panelHeight(tester),
      lessThanOrEqualTo(AdaptiveChatInputBar.kPanelMaxHeight),
    );

    // Чипсы листаются прямо во время набора...
    await tester.drag(find.byKey(_scrollKey), const Offset(0, -60));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // ...и прокрутка НЕ убирает клавиатуру: фокус поля сохранён.
    // L7-composer-chips-icons-heal1 (warning 151:27): геттер
    // EditableText.focusNode не nullable — «!» снят.
    final field = tester.widget<EditableText>(
        find.byType(EditableText).first);
    expect(field.focusNode.hasFocus, isTrue);

    // Панель при наборе ниже, чем в спокойном состоянии: чат виден.
    expect(_panelHeight(tester), lessThan(beforePanel));
  });

  testWidgets('L7-T-ICONS: иконки чипсов, заголовка и pending-карточки '
      'больше прежних', (tester) async {
    _narrowViewport(tester);
    await tester.pumpWidget(_barHost(_videoCapsWithManyChips()));
    await tester.pumpAndSettle();

    // L10: полный список пресетов свёрнут — раскрываем.
    await _expandChips(tester);

    // Значки пропорций (и остальных параметров) в чипсах:
    // L10 увеличил 17 -> 19 (изначально было 14).
    final cropIcon = find.byWidgetPredicate(
        (w) => w is Icon && w.icon == Icons.aspect_ratio);
    expect(cropIcon, findsWidgets);
    expect(tester.widget<Icon>(cropIcon.first).size, 19);

    // Иконка слева от чипа «Видео»: L10 увеличил 18 -> 20 (было 15).
    final camIcon = find.byWidgetPredicate(
        (w) => w is Icon && w.icon == Icons.videocam_rounded);
    expect(camIcon, findsOneWidget);
    expect(tester.widget<Icon>(camIcon).size, 20);

    // Иконка в кружочке pending-карточки: 24 (было 18).
    final msg = ChatMessage(
      id: 'l7-pending',
      role: 'assistant',
      content: '',
      parts: <MessagePart>[
        PendingPart(
          name: 'Создание изображения',
          progress: 40.0,
          jobId: 'job-l7',
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MessageView(message: msg),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final pendingIcon = find.byWidgetPredicate(
        (w) => w is Icon && w.icon == Icons.image_outlined);
    expect(pendingIcon, findsOneWidget);
    expect(tester.widget<Icon>(pendingIcon).size, 24);
  });
}
