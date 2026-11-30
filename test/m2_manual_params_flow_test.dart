// Тесты задачи M2-flow-catalog-chips-and-seed-restore.
//
// Покрывают приёмочную таблицу:
//  - M2-T-RANGE-SHORTCUT-CHIPS: чипсы-ярлыки min/дефолт/max из каталога,
//    выдуманных чипсов диапазона нет, дефолт — defaultValue каталога,
//    сохранение листа с одним Seed не меняет чипсы и не теряет seed;
//  - M2-T-KEEP-SELECTION: выбранный чипс пропорции не сбрасывается молча;
//  - M2-T-CATALOG-CHIPS-KEPT: чипсы каталога в листе не исчезают после
//    сохранения урезанного override;
//  - M2-T-SEED-SPEC-FALLBACK: seed из spec.seed доходит до тела запроса
//    и в toPolzaMediaInput;
//  - M2-T-RESET-CLEARS-STORE: «Сбросить к значениям каталога» удаляет
//    override из UserParamOverrideStore и возвращает чипсы каталога.
//
// Примечание: тесты импортируют lib по относительным путям
// ('../lib/...') — исходники lib сами используют относительные
// импорты, поэтому граф библиотек не дублируется.
//
// V7-3-video-duration-pipeline-heal1 (лог CI run 46528513814, шаг
// Analyze Code): тип onDurationChanged панели в 79c971c стал
// ValueChanged<int?>? (длительность nullable — V7-3, Б3). Хост теста
// _Host и параметр _pumpBar обновлены на ValueChanged<int?>?;
// tear-off durations.add обёрнут в замыкание с проверкой на null
// (void Function(int) не присваивается void Function(int?)?).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/active_model_controller.dart';
import '../lib/core/generation/model_type_override_store.dart' show ModelTypes;
import '../lib/core/generation/parameter_translator.dart';
import '../lib/core/generation/user_param_override_store.dart';
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/param_spec.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

const String _modelRange = 'm2-range-model';
const String _modelRatio = 'm2-ratio-model';
const String _modelRes = 'm2-res-model';
const String _modelReset = 'm2-reset-model';

ActiveModelCapabilities _caps(
  String id,
  ActiveModelKind kind,
  ModelParameters? params,
) {
  return ActiveModelCapabilities(
    modelId: id,
    normalizedId: id,
    kind: kind,
    params: params,
    vision: false,
    reasoning: false,
    reasoningLevels: const <String>[],
    reasoningDefault: '',
    reasoningNoneAllowed: true,
    supportsNativeSearch: false,
    maxReferenceImages: null,
  );
}

/// Хост с MaterialApp: панель ввода в медиа-режиме (модель передаётся
/// через modelType, конфиг — заведомо компилируемый TextModelConfig).
class _Host extends StatelessWidget {
  final ActiveModelCapabilities caps;
  final String modelType;
  final ValueChanged<String>? onAspectRatioChanged;
  final ValueChanged<int?>? onDurationChanged;
  final ValueChanged<int?>? onSeedChanged;

  const _Host({
    required this.caps,
    required this.modelType,
    this.onAspectRatioChanged,
    this.onDurationChanged,
    this.onSeedChanged,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          capabilities: caps,
          modelType: modelType,
          onAspectRatioChanged: onAspectRatioChanged,
          onDurationChanged: onDurationChanged,
          onSeedChanged: onSeedChanged,
        ),
      ),
    );
  }
}

Future<void> _pumpBar(
  WidgetTester tester, {
  required ActiveModelCapabilities caps,
  required String modelType,
  ValueChanged<String>? onRatio,
  ValueChanged<int?>? onDuration,
  ValueChanged<int?>? onSeed,
}) async {
  await tester.pumpWidget(_Host(
    caps: caps,
    modelType: modelType,
    onAspectRatioChanged: onRatio,
    onDurationChanged: onDuration,
    onSeedChanged: onSeed,
  ));
  await tester.pumpAndSettle();
}

/// Крупная поверхность: шторка параметров помещается без прокрутки.
Future<void> _bigSurface(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1000, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

/// Открыть лист «Свои параметры модели».
Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('Параметры'));
  await tester.pumpAndSettle();
}

/// Сохранить лист (кнопка с ключом живого теста M1).
Future<void> _saveSheet(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(const ValueKey('m1_save_button')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('m1_save_button')));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // Чистим статику выбранных медиа-параметров между тестами.
    ActiveModelController.updateSelectedMediaParams(clearNulls: true);
  });

  testWidgets(
    'M2-T-RANGE-SHORTCUT-CHIPS: чипсы min/дефолт/max, без выдуманных, дефолт 5с, seed 12345',
    (tester) async {
      await _bigSurface(tester);
      final ratios = <String>[];
      final durations = <int>[];
      final seeds = <int?>[];
      final caps = _caps(
        _modelRange,
        ActiveModelKind.video,
        ModelParameters(
          aspectRatios: const <String>['16:9'],
          durations: DurationRange(min: 3, max: 15, defaultValue: 5),
          resolutions: const <String>['720p'],
          sizes: const <String>[],
          qualities: const <String>[],
          constraints: const <String>[],
          type: 'video',
          confidence: 'catalog',
          isUserDefined: false,
        ),
      );
      await _pumpBar(
        tester,
        caps: caps,
        modelType: ModelTypes.video,
        onRatio: ratios.add,
        // heal1: onDuration стал ValueChanged<int?>? — tear-off
        // durations.add (void Function(int)) больше не присваивается;
        // фильтруем null в замыкании.
        onDuration: (d) {
          if (d != null) durations.add(d);
        },
        onSeed: seeds.add,
      );

      // Ровно три чипса-ярлыка каталога (min/дефолт/max), выдуманных
      // значений разворачивания диапазона нет.
      expect(find.text('3с'), findsOneWidget);
      expect(find.text('5с'), findsOneWidget);
      expect(find.text('15с'), findsOneWidget);
      expect(find.text('8с'), findsNothing);
      expect(find.text('13с'), findsNothing);
      // Выбранная длительность — дефолт каталога (5), а не первый чипс.
      expect(ActiveModelController.selectedDuration, 5);
      expect(durations.last, 5);

      // Лист: поле длительностей остаётся '3-15', вводим только Seed.
      await _openSheet(tester);
      final durationsField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Длительности (для видео)'),
      );
      expect(durationsField.controller!.text, '3-15');
      await tester.enterText(
        find.byKey(const ValueKey('m1_seed_field')),
        '12345',
      );
      await _saveSheet(tester);

      // После сохранения чипсы не изменились, seed дошёл до контроллера,
      // длительность осталась дефолтом каталога.
      expect(find.text('3с'), findsOneWidget);
      expect(find.text('5с'), findsOneWidget);
      expect(find.text('15с'), findsOneWidget);
      expect(find.text('8с'), findsNothing);
      expect(find.text('13с'), findsNothing);
      expect(ActiveModelController.selectedSeed, 12345);
      expect(seeds.last, 12345);
      expect(ActiveModelController.selectedDuration, 5);
      expect(durations.last, 5);

      final saved = await userParamOverrideStore.load(_modelRange);
      expect(saved, isNotNull);
      expect(saved!.seed, 12345);
      // Диапазон каталога сохранён как диапазон (duration_default = 5).
      expect(saved.durations!.defaultValue, 5);
    },
  );

  testWidgets(
    'M2-T-KEEP-SELECTION: выбранный чипс 9:16 не сбрасывается молча на 16:9',
    (tester) async {
      await _bigSurface(tester);
      final ratios = <String>[];
      final seeds = <int?>[];
      final caps = _caps(
        _modelRatio,
        ActiveModelKind.image,
        ModelParameters(
          aspectRatios: const <String>['16:9', '9:16', 'auto'],
          resolutions: const <String>[],
          sizes: const <String>[],
          qualities: const <String>[],
          constraints: const <String>[],
          type: 'image',
          confidence: 'catalog',
          isUserDefined: false,
        ),
      );
      await _pumpBar(
        tester,
        caps: caps,
        modelType: ModelTypes.image,
        onRatio: ratios.add,
        onSeed: seeds.add,
      );

      // Выбираем '9:16' на панели.
      await tester.tap(find.text('9:16'));
      await tester.pumpAndSettle();
      expect(ActiveModelController.selectedAspectRatio, '9:16');

      // Лист: только Seed, поле Пропорции не трогаем ('16:9, 9:16, auto').
      await _openSheet(tester);
      await tester.enterText(
        find.byKey(const ValueKey('m1_seed_field')),
        '42',
      );
      await _saveSheet(tester);

      expect(ActiveModelController.selectedAspectRatio, '9:16');
      expect(ratios.last, '9:16');
      expect(ActiveModelController.selectedSeed, 42);
    },
  );

  testWidgets(
    'M2-T-CATALOG-CHIPS-KEPT: после сохранения 720p в листе остаются все 4 чипса каталога',
    (tester) async {
      await _bigSurface(tester);
      final caps = _caps(
        _modelRes,
        ActiveModelKind.image,
        ModelParameters(
          aspectRatios: const <String>[],
          resolutions: const <String>['360p', '720p', '1080p', '4k'],
          sizes: const <String>[],
          qualities: const <String>[],
          constraints: const <String>[],
          type: 'image',
          confidence: 'catalog',
          isUserDefined: false,
        ),
      );
      await _pumpBar(tester, caps: caps, modelType: ModelTypes.image);

      // Первый проход: сохраняем override с одним чипсом '720p'.
      await _openSheet(tester);
      // Шторка — единственный SingleChildScrollView в дереве: скоупим
      // чипс листа, чтобы не задеть чипс панели за модальным барьером.
      final sheetChip = find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.text('720p'),
      );
      expect(sheetChip, findsOneWidget);
      await tester.tap(sheetChip);
      await tester.pumpAndSettle();
      await _saveSheet(tester);
      expect(await userParamOverrideStore.load(_modelRes), isNotNull);

      // Второй проход: в листе — все 4 чипса каталога.
      await _openSheet(tester);
      final sheetScope = find.byType(SingleChildScrollView);
      expect(
        find.descendant(of: sheetScope, matching: find.text('360p')),
        findsOneWidget,
      );
      // '720p' есть и в чипсе, и в тексте поля (initial = override).
      expect(
        find.descendant(of: sheetScope, matching: find.text('720p')),
        findsWidgets,
      );
      expect(
        find.descendant(of: sheetScope, matching: find.text('1080p')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: sheetScope, matching: find.text('4k')),
        findsOneWidget,
      );
    },
  );

  test(
    'M2-T-SEED-SPEC-FALLBACK: seed из spec.seed доходит до тела запроса и toPolzaMediaInput',
    () {
      final spec = ModelParameters(
        aspectRatios: const <String>['16:9'],
        durations: DurationRange(min: 4, max: 15, defaultValue: 15),
        resolutions: const <String>['720p'],
        sizes: const <String>[],
        qualities: const <String>[],
        constraints: const <String>[],
        seed: 777,
        type: 'video',
        confidence: 'catalog',
        isUserDefined: false,
      );
      final body = ParameterTranslator.toVideoBody(
        const UniversalParams(),
        spec,
      );
      expect(body['seed'], 777);

      final input = ParameterTranslator.toPolzaMediaInput(
        'кадр',
        body,
        isVideo: true,
      );
      expect(input['seed'], 777);
    },
  );

  testWidgets(
    'M2-T-RESET-CLEARS-STORE: «Сбросить к значениям каталога» удаляет override из хранилища',
    (tester) async {
      await _bigSurface(tester);
      final seeds = <int?>[];
      final caps = _caps(
        _modelReset,
        ActiveModelKind.image,
        ModelParameters(
          aspectRatios: const <String>[],
          resolutions: const <String>['360p', '720p', '1080p', '4k'],
          sizes: const <String>[],
          qualities: const <String>[],
          constraints: const <String>[],
          type: 'image',
          confidence: 'catalog',
          isUserDefined: false,
        ),
      );
      await _pumpBar(
        tester,
        caps: caps,
        modelType: ModelTypes.image,
        onSeed: seeds.add,
      );

      // Сохраняем override с одним чипсом '720p'.
      await _openSheet(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.text('720p'),
        ),
      );
      await tester.pumpAndSettle();
      await _saveSheet(tester);
      final saved = await userParamOverrideStore.load(_modelReset);
      expect(saved, isNotNull);

      // Второй лист: «Сбросить к значениям каталога» → «Сохранить».
      await _openSheet(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('m2_reset_catalog_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('m2_reset_catalog_button')),
      );
      await tester.pumpAndSettle();
      await _saveSheet(tester);

      // Override удалён из хранилища, панель снова показывает все
      // чипсы каталога, seed сброшен.
      expect(await userParamOverrideStore.load(_modelReset), isNull);
      expect(find.text('360p'), findsOneWidget);
      expect(find.text('720p'), findsOneWidget);
      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('4k'), findsOneWidget);
      expect(seeds.last, isNull);
    },
  );
}
