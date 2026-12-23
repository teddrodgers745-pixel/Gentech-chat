// Copyright (c) 2026 Minkail. All rights reserved.

// M3-pure-catalog-reset-and-seed: живые тесты чистых параметров каталога,
// рабочего сброса к каталогу, честных подсказок и переживающего смену
// модели seed. Полный путь UI (AdaptiveChatInputBar) → лист
// (ManualParamsSheet) → UserParamOverrideStore → ActiveModelController
// (selected*/onSeedChanged) → панель.
//
// Относительные импорты используются сознательно (независимость от имени
// пакета) и подавляют линт avoid_relative_lib_imports.
// ignore_for_file: avoid_relative_lib_imports

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/active_model_controller.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/generation/user_param_override_store.dart';
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/param_spec.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

/// Чистый каталог видео-модели: длительности [4, 8, 12],
/// пропорции ['16:9', '9:16'].
ModelParameters _pureVideo() => ModelParameters(
      type: 'video',
      aspectRatios: const <String>['16:9', '9:16'],
      durations: DurationRange(discrete: const <int>[4, 8, 12]),
      confidence: 'catalog',
    );

ActiveModelCapabilities _caps({
  required String id,
  required ActiveModelKind kind,
  ModelParameters? params,
  ModelParameters? catalogParams,
}) =>
    ActiveModelCapabilities(
      modelId: id,
      normalizedId: id,
      kind: kind,
      params: params,
      catalogParams: catalogParams,
    );

/// Хост панели ввода: ключ AdaptiveChatInputBar = normalizedId + тип —
/// как в ChatScreen, смена caps с другим normalizedId пересоздаёт
/// состояние панели (initState), той же моделью — не пересоздаёт
/// (didUpdateWidget). Все события seed записываются в [seedEvents].
class _BarHost extends StatefulWidget {
  const _BarHost({required this.caps, required this.seedEvents});

  final ActiveModelCapabilities caps;
  final List<int?> seedEvents;

  @override
  State<_BarHost> createState() => _BarHostState();
}

class _BarHostState extends State<_BarHost> {
  @override
  Widget build(BuildContext context) {
    return AdaptiveChatInputBar(
      key: ValueKey('${widget.caps.normalizedId}:${widget.caps.kind.name}'),
      config: const TextModelConfig(),
      capabilities: widget.caps,
      modelType: widget.caps.kind == ActiveModelKind.video
          ? ModelTypes.video
          : ModelTypes.image,
      onSeedChanged: widget.seedEvents.add,
    );
  }
}

Future<void> _pump(
  WidgetTester tester,
  ActiveModelCapabilities caps,
  List<int?> seedEvents,
) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: _BarHost(caps: caps, seedEvents: seedEvents),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _openSheet(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Параметры'));
  await tester.tap(find.text('Параметры'));
  await tester.pumpAndSettle();
}

Future<void> _tapSave(WidgetTester tester) async {
  final save = find.byKey(const ValueKey('m1_save_button'));
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  await tester.tap(save);
  await tester.pumpAndSettle();
}

Future<void> _tapReset(WidgetTester tester) async {
  final reset = find.byKey(const ValueKey('m2_reset_catalog_button'));
  await tester.ensureVisible(reset);
  await tester.pumpAndSettle();
  await tester.tap(reset);
  await tester.pumpAndSettle();
}

/// L10-chip-summary: чипсы панели по умолчанию свёрнуты в строку
/// сводки — перед проверкой чипсов панели список раскрывается.
Future<void> _expandPanelChips(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('l15_param_duration')));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  setUp(() {
    // Статика контроллера изолированы между тестами.
    ActiveModelController.updateSelectedMediaParams(clearNulls: true);
  });

  // M3-T-STORE-CLEAR (п.7): clear удаляет запись из хранилища —
  // loadForModel после clear возвращает null (включая записи, сохранённые
  // под нормализованным ключом).
  test('M3-T-STORE-CLEAR: userParamOverrideStore.clear удаляет запись',
      () async {
    await userParamOverrideStore.save(
      'm3-store-key',
      ModelParameters(
        seed: 7,
        confidence: 'user',
        isUserDefined: true,
      ),
    );
    final loaded = await userParamOverrideStore.loadForModel('m3-store-key');
    expect(loaded?.seed, 7);
    await userParamOverrideStore.clear('m3-store-key');
    expect(
      await userParamOverrideStore.loadForModel('m3-store-key'),
      isNull,
    );
  });

  testWidgets(
      'M3-T-PANEL-KEEPS-CHIPS: override [4] оставляет все чипсы каталога',
      (tester) async {
    final pure = _pureVideo();
    final seedEvents = <int?>[];
    await _pump(
      tester,
      _caps(
        id: 'm3-video',
        kind: ActiveModelKind.video,
        params: pure,
        catalogParams: pure,
      ),
      seedEvents,
    );

    // Лист: тап по чипсу '4' и «Сохранить».
    await _openSheet(tester);
    await tester.ensureVisible(find.text('4'));
    await tester.tap(find.text('4'));
    await tester.pumpAndSettle();
    await _tapSave(tester);

    // Override сохранён.
    final saved = await userParamOverrideStore.loadForModel('m3-video');
    expect(saved, isNotNull);
    expect(saved!.durations?.discrete, const <int>[4]);
    // Выбранная длительность — 4.
    expect(ActiveModelController.selectedDuration, 4);
    // L10: чипсы панели свёрнуты в строку сводки — раскрываем список.
    await _expandPanelChips(tester);
    // На панели остались ВСЕ чипсы каталога, '4с' — выбран.
    expect(find.text('4с'), findsOneWidget);
    expect(find.text('8с'), findsOneWidget);
    expect(find.text('12с'), findsOneWidget);
  });

  testWidgets(
      'M3-T-SHEET-KEEPS-CHIPS: повторное открытие листа показывает все '
      'чипсы каталога при override [4]', (tester) async {
    final pure = _pureVideo();
    // merged-параметры (caps.params), урезанные до сохранённого override.
    final merged = ModelParameters(
      type: 'video',
      aspectRatios: const <String>['16:9', '9:16'],
      durations: DurationRange(discrete: const <int>[4]),
      confidence: 'user',
      isUserDefined: true,
    );
    await userParamOverrideStore.save('m3-video2', merged);
    final seedEvents = <int?>[];
    await _pump(
      tester,
      _caps(
        id: 'm3-video2',
        kind: ActiveModelKind.video,
        params: merged,
        catalogParams: pure,
      ),
      seedEvents,
    );

    await _openSheet(tester);

    // Под «Длительности» — ВСЕ чипсы каталога ['4', '8', '12'],
    // а не один '4' (раньше merged params урезал список).
    expect(find.text('8'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text('4'), findsWidgets);
  });

  testWidgets(
      'M3-T-RESET-CLEARS: сброс + сохранение удаляет override '
      'длительностей', (tester) async {
    final pure = _pureVideo();
    final override = ModelParameters(
      type: 'video',
      durations: DurationRange(discrete: const <int>[4]),
      confidence: 'user',
      isUserDefined: true,
    );
    await userParamOverrideStore.save('m3-reset', override);
    final seedEvents = <int?>[];
    await _pump(
      tester,
      _caps(
        id: 'm3-reset',
        kind: ActiveModelKind.video,
        params: override,
        catalogParams: pure,
      ),
      seedEvents,
    );

    await _openSheet(tester);
    await _tapReset(tester);

    // Поле длительностей восстановлено к каталогу '4, 8, 12'.
    expect(find.text('4, 8, 12'), findsOneWidget);

    await _tapSave(tester);

    // Лист закрыт БЕЗ снекбара «Заполните хотя бы одно поле».
    expect(find.text('СВОИ ПАРАМЕТРЫ МОДЕЛИ'), findsNothing);
    expect(find.text('Заполните хотя бы одно поле'), findsNothing);
    // Override удалён из хранилища, seed очищен.
    expect(
      await userParamOverrideStore.loadForModel('m3-reset'),
      isNull,
    );
    expect(ActiveModelController.selectedSeed, isNull);
  });

  testWidgets(
      'M3-T-RESET-CLEARS (seed-only): сброс + сохранение очищает seed '
      'у модели без параметров каталога', (tester) async {
    final seedEvents = <int?>[];
    // Модель без параметров каталога: caps.params и catalogParams null.
    await _pump(
      tester,
      _caps(id: 'm3-seed-only', kind: ActiveModelKind.video),
      seedEvents,
    );

    // Сохраняем override «только Seed = 777».
    await _openSheet(tester);
    await tester.enterText(
      find.byKey(const ValueKey('m1_seed_field')),
      '777',
    );
    await tester.pumpAndSettle();
    await _tapSave(tester);
    final saved = await userParamOverrideStore.loadForModel('m3-seed-only');
    expect(saved?.seed, 777);
    expect(seedEvents.last, 777);

    // Повторное открытие листа, сброс и сохранение: seed очищен.
    await _openSheet(tester);
    expect(find.text('777'), findsOneWidget);
    await _tapReset(tester);
    expect(find.text('777'), findsNothing);
    await _tapSave(tester);

    // Лист закрыт без блокирующего снекбара; override удалён.
    expect(find.text('СВОИ ПАРАМЕТРЫ МОДЕЛИ'), findsNothing);
    expect(find.text('Заполните хотя бы одно поле'), findsNothing);
    expect(
      await userParamOverrideStore.loadForModel('m3-seed-only'),
      isNull,
    );
    expect(ActiveModelController.selectedSeed, isNull);
  });

  testWidgets(
      'M3-T-SEED-SURVIVES: seed 12345 переживает смену модели A → B → A',
      (tester) async {
    final seedEvents = <int?>[];

    // Модель A: merged params несут override-seed 12345 (isUserDefined).
    final paramsA = ModelParameters(
      type: 'video',
      aspectRatios: const <String>['16:9'],
      durations: DurationRange(discrete: const <int>[4, 8, 12]),
      seed: 12345,
      confidence: 'user',
      isUserDefined: true,
    );
    final pureA = _pureVideo();
    final capsA = _caps(
      id: 'm3-model-a',
      kind: ActiveModelKind.video,
      params: paramsA,
      catalogParams: pureA,
    );

    // Модель B: без override, seed нет.
    final paramsB = ModelParameters(
      type: 'video',
      aspectRatios: const <String>['16:9'],
      durations: DurationRange(discrete: const <int>[5, 10]),
      confidence: 'catalog',
    );
    final capsB = _caps(
      id: 'm3-model-b',
      kind: ActiveModelKind.video,
      params: paramsB,
      catalogParams: paramsB,
    );

    // A: seed 12345 восстановлен из merged caps и сообщён в ChatScreen.
    await _pump(tester, capsA, seedEvents);
    expect(ActiveModelController.selectedSeed, 12345);
    expect(seedEvents, contains(12345));

    // A → B: seed очищен (не переживает чужую модель), onSeedChanged(null).
    await _pump(tester, capsB, seedEvents);
    expect(ActiveModelController.selectedSeed, isNull);
    expect(seedEvents.last, isNull);

    // B → A: seed 12345 вернулся БЕЗ повторного открытия листа.
    await _pump(tester, capsA, seedEvents);
    expect(ActiveModelController.selectedSeed, 12345);
    expect(seedEvents.last, 12345);
  });

  testWidgets(
      'M3-T-SIZE-QUALITY-HINTS: честные подсказки для полей без каталога',
      (tester) async {
    // sizes и qualities в каталоге пустые.
    final pure = ModelParameters(
      type: 'image',
      aspectRatios: const <String>['1:1'],
      confidence: 'catalog',
    );
    final seedEvents = <int?>[];
    await _pump(
      tester,
      _caps(
        id: 'm3-img-hints',
        kind: ActiveModelKind.image,
        params: pure,
        catalogParams: pure,
      ),
      seedEvents,
    );

    await _openSheet(tester);

    // «Размеры»: в Polza Media API поле не отправляется.
    expect(
      find.textContaining('Polza Media API'),
      findsOneWidget,
    );
    // «Качество»: свободный ввод, модель может не принять значение.
    expect(
      find.textContaining('модель может не принять'),
      findsOneWidget,
    );
  });
}
