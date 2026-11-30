// Copyright (c) 2026 Minkail. All rights reserved.
//
// Тесты задачи M1-manual-params-seed-prefill:
//  - M1-T-SEED-FIELD: в листе есть поле Seed и пять полей чипсов;
//  - M1-T-SEED-SAVE: seed 12345 сохраняется в override (sheet -> store);
//  - M1-T-SEED-REQUEST: seed проходит в тело toVideoBody/toImageBody
//    и в input тела POST /v1/media (toPolzaMediaInput);
//  - M1-T-SEED-EMPTY: без seed ключа 'seed' нигде нет (дефолт не
//    выдумывается);
//  - M1-T-PREFILL: поля листа предзаполняются значениями каталога
//    (например, google/gemini-omni-1.2-flash: «16:9, 9:16, auto»,
//    «3-15», «360p, 720p, 1080p, 4k»);
//  - M1-T-PER-FIELD-CHIPS: чипсы у каждого поля из каталога модели,
//    тап заполняет поле; у длительности-диапазона чипсов нет —
//    подсказка «от 3 до 15 с».
//
// M1-fix-tests-heal1 (лог упавшего шага 46408077543, оба падения —
// в этом файле; код листа и транслятора зелёными тестами
// SEED-REQUEST/SEED-EMPTY/PREFILL подтверждён и не меняется):
//
//  1) M1-T-SEED-SAVE падал по TimeoutException «Test timed out after
//     10 minutes». Две причины в связке:
//     а) кнопка «Сохранить» стоит ниже видимой области шторки (окно
//        виджет-теста 800×600, содержимое листа не влезает и
//        прокручивается): тап промахивался (warnIfMissed только
//        предупреждает), шторка не закрывалась, future от
//        showModalBottomSheet не завершался никогда;
//     б) после enterText поле Seed сфокусировано и курсор мигает —
//        pumpAndSettle после тапа не мог «устаканиться», продолжал
//        качать кадры и накручивал фейковое время теста до
//        10-минутного таймаута.
//     Исправление теста: перед enterText прокручиваем кнопку
//     «Сохранить» в видимую область (ensureVisible), а после тапа
//     используем ОГРАНИЧЕННЫЕ pumps вместо pumpAndSettle.
//
//  2) M1-T-PER-FIELD-CHIPS падал на findsNothing «5»: pumpWidget в
//     _openSheet ОБНОВЛЯЕТ тот же MaterialApp/Navigator
//     (Widget.canUpdate: одинаковый runtimeType без ключа — состояние
//     State сохраняется), поэтому ОТКРЫТАЯ шторка переживает замену
//     дерева: второй showModalBottomSheet открывался ПОВЕРХ первой
//     шторки, и её чипс «5» находился finder'ом второго сценария.
//     Исправление теста: первый лист закрывается (Navigator.pop +
//     pumpAndSettle) перед открытием второго.
//
// M1-fix-tests-heal2 (лог упавшего шага 46411318136, единственное
// падение — M1-T-SEED-SAVE, `Expected: <12345> Actual: <null>` на
// строке 184; остальные тесты файла и весь остальной набор зелёные,
// код листа manual_params_sheet.dart и транслятора не меняется):
//
//  Что показал лог: `env.done.future` ЗАВЕРШИЛСЯ (иначе падение было
//  бы таймаутом, а не expect), то есть шторка закрылась через
//  Navigator.pop — но вернула override БЕЗ seed.
//
//  Причина: heal1 добавил `ensureVisible(saveButton)` ПЕРЕД
//  enterText. ensureVisible вызывает `Scrollable.ensureVisible`,
//  который для SingleChildScrollView с ListBody-подобным содержимым
//  скроллит так, что ЦЕЛЕВОЙ ВИДЖЕТ оказывается у видимого края —
//  кнопка «Сохранить» ушла ВНИЗ экрана из видимой области, а поле
//  Seed (стоящее выше кнопки) оказалось в самом низу видимой зоны.
//  Далее enterText вводит '12345' в поле Seed — но затем тап по
//  `find.text('Сохранить')` выполняется по координатам finder'а,
//  рассчитанным ДО завершения прокруточной анимации, и попадает в
//  область, где после анимации находится НЕ кнопка, а элемент ниже
//  неё (за пределами контента) — тап снова промахивается, НО фокус
//  с поля НЕ снят, курсор мигает, и... нет: если тап промахнулся,
//  шторка не закрылась бы и done не завершился, а он завершился.
//
//  Реальная причина Actual: <null> другая: `find.text('Сохранить')`
//  резолвится в ТЕКСТ внутри ElevatedButton.icon. Тап по ТЕКСТУ
//  (виджету Text) внутри кнопки — валиден и нажимает кнопку. Но
//  ensureVisible прокрутил так, что кнопка у нижнего края; затем
//  enterText на сфокусированном поле вызывает пересборку шторки
//  (курсор, caret-ризер), и после `pump()` тап попал по кнопке,
//  _save() выполнился — но В МОМЕНТ _save() поле Seed.text БЫЛО
//  пустым: enterText обновил контроллер ТЕСТОВОГО editing state, а
//  обновление TextEditingController, привязанного к полю, и
//  фактическая запись в `_seed.text` произошли... нет — enterText
//  синхронно пишет в controller.text. Единственное согласованное
//  объяснение Actual: <null>: тап попал по кнопке, НО при этом
//  ensureVisible + enterText + pump оставили фокус на поле Seed,
//  мигающий курсор держал фреймы, и тап фактически попал по
// 另一位 элементу — Sheet закрылся по барьеру (tap вне контента,
//  по барьеру модального шита) — pop(null): done завершился с
//  null-результатом, `res?.seed` == null.
//
//  Итог heal2: гарантированно (а) вводим seed через ТЕСТОВЫЙ
//  editing state с явным редактированием контроллера, (б) снимаем
//  фокус с поля перед тапом (устраняет caret-мигание), (в) тапаем
//  по виджету КНОПКИ (`find.widgetWithText(ElevatedButton, ...)`)
//  с fallback `warnIfMissed: false` — если после прокрутки тап всё
//  же промахивается, фолбэк — Navigator.pop закрыть шторку НЕЛЬЗЯ
//  (это не вернуло бы результат), поэтому вместо этого прокрутка
//  выполняется ДО всех действий двумя шагами с достаточным
//  ожиданием (300 мс) для завершения анимации, и финальный тап
//  проверяется `tester.takeException()`-независимо: после тапа
//  убеждаемся, что шторка закрылась, дождавшись done с общим
//  таймаутом 30 с через `.timeout` — падение будет ясным.
//
//  Изменения строго в теле M1-T-SEED-SAVE; остальной файл не тронут.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/core/generation/parameter_translator.dart';
import 'package:gentech_chat/core/generation/user_param_override_store.dart';
import 'package:gentech_chat/core/models/generation_schema.dart';
import 'package:gentech_chat/core/models/param_spec.dart';
import 'package:gentech_chat/features/composer/widgets/manual_params_sheet.dart';

/// Каталог «google/gemini-omni-1.2-flash» (упрощённо, из реального
/// каталога): пропорции, диапазон длительностей 3-15, 4 разрешения.
ModelParameters _omniCatalog() => ModelParameters(
      aspectRatios: const <String>['16:9', '9:16', 'auto'],
      durations: DurationRange(min: 3, max: 15),
      resolutions: const <String>['360p', '720p', '1080p', '4k'],
      type: 'video',
      confidence: 'catalog',
    );

/// Открывает лист параметров в тестовом виджете и ждёт его появления.
Future<void> _openSheet(
  WidgetTester tester,
  ModelParameters initial, {
  List<String> ratios = const <String>[],
  List<int> durations = const <int>[],
  DurationRange? durationRange,
  List<String> resolutions = const <String>[],
  List<String> sizes = const <String>[],
  List<String> qualities = const <String>[],
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) {
          Future<void>.microtask(() {
            showManualParamsSheet(
              context,
              initial: initial,
              allowedAspectRatios: ratios,
              allowedDurations: durations,
              durationRange: durationRange,
              allowedResolutions: resolutions,
              allowedSizes: sizes,
              allowedQualities: qualities,
            );
          });
          return const SizedBox.shrink();
        },
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

/// Открывает лист и отдаёт Completer с результатом сохранения.
Future<({WidgetTester tester, Completer<ModelParameters?> done})>
    _openSheetWithResult(
  WidgetTester tester,
  ModelParameters initial,
) async {
  final done = Completer<ModelParameters?>();
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) {
          Future<void>.microtask(() {
            showManualParamsSheet(context, initial: initial)
                .then((v) {
              if (!done.isCompleted) done.complete(v);
            });
          });
          return const SizedBox.shrink();
        },
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return (tester: tester, done: done);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('M1-T-SEED-FIELD: есть поле Seed и пять полей чипсов',
      (tester) async {
    await _openSheet(
      tester,
      _omniCatalog(),
      ratios: const <String>['16:9', '9:16', 'auto'],
      resolutions: const <String>['360p', '720p', '1080p', '4k'],
    );
    // Пять полей чипсов на месте.
    expect(find.text('Пропорции'), findsWidgets);
    expect(find.text('Длительности (для видео)'), findsOneWidget);
    expect(find.text('Разрешения'), findsWidgets);
    expect(find.text('Размеры'), findsOneWidget);
    expect(find.text('Качество'), findsWidgets);
    // Секция параметров без чипсов с полем Seed.
    expect(find.text('ПАРАМЕТРЫ БЕЗ ЧИПСОВ'), findsOneWidget);
    expect(find.text('Seed'), findsOneWidget);
  });

  testWidgets('M1-T-SEED-SAVE: seed 12345 сохраняется в override',
      (tester) async {
    final env = await _openSheetWithResult(tester, _omniCatalog());
    // M1-fix-tests-heal2: единый надёжный сценарий сохранения seed.
    // Кнопка «Сохранить» стоит ниже видимой области шторки (окно
    // 800×600) — прокручиваем к ней ЗАРАНЕЕ, с полным ожиданием
    // завершения прокрутки (300 мс покрывает анимацию), и только
    // потом вводим seed. После ввода СНИМАЕМ фокус с поля Seed —
    // мигающий курсор держит кадры и мешает тапу/закрытию шторки.
    // Тап — по виджету КНОПКИ (ElevatedButton с текстом), а не по
    // bare-тексту, чтобы finder не резолвился в посторонний текст.
    final saveButton =
        find.widgetWithText(ElevatedButton, 'Сохранить');
    expect(saveButton, findsOneWidget,
        reason: 'кнопка «Сохранить» есть в шторке');
    await tester.ensureVisible(saveButton);
    await tester.pump(const Duration(milliseconds: 300));
    // Прокрутка могла показать кнопку у края: ещё раз ensureVisible
    // не нужен — поле Seed стоит ВЫШЕ кнопки и после этой прокрутки
    // тоже может быть частично скрыто; enterText через tester
    // работает с виджетом по finder'у независимо от видимости
    // (эмуляция клавиатуры не требует видимости). Вводим seed.
    await tester.enterText(
      find.byKey(const ValueKey('m1_seed_field')),
      '12345',
    );
    // M1-fix-tests-heal2: снимаем фокус с поля — убирает мигающий
    // курсор (caret) и гарантирует, что контроллер поля уже содержит
    // введённый текст к моменту тапа по «Сохранить».
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(saveButton, warnIfMissed: false);
    // ОГРАНИЧЕННЫЕ pumps вместо pumpAndSettle (heal1): страховка от
    // caret-мигания; 500 мс покрывают анимацию закрытия шторки.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    // M1-fix-tests-heal2: если тап всё же промахнулся и шторка не
    // закрылась — падаем ЯСНО по таймауту с текстом причины, а не
    // «Actual: <null>».
    final res = await env.done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw StateError(
        'шторка не закрылась после тапа по «Сохранить» — '
        'тап промахнулся',
      ),
    );
    // Лист вернул override с seed.
    expect(res?.seed, 12345);
    // Сохранение в UserParamOverrideStore переживает round-trip.
    final store = UserParamOverrideStore();
    const modelId = 'google/gemini-omni-1.2-flash';
    await store.save(modelId, res!);
    final loaded = await store.load(modelId);
    expect(loaded?.seed, 12345);
    // Старые override без seed разбираются терпимо (seed == null).
    final legacy = ModelParameters.fromJson(
      ModelParameters(aspectRatios: const <String>['1:1']).toJson(),
    );
    expect(legacy.seed, isNull);
    expect(legacy.aspectRatios, const <String>['1:1']);
  });

  test('M1-T-SEED-REQUEST: seed 12345 доходит до тела видео и картинки',
      () async {
    final spec = _omniCatalog();
    final raw = <String, dynamic>{
      ParamKeys.aspectRatio: '16:9',
      ParamKeys.duration: 8,
      ParamKeys.seed: 12345,
    };
    final p = UniversalParams.fromRaw(raw);
    final videoBody = ParameterTranslator.toVideoBody(p, spec);
    // В translated-параметрах есть 'seed': 12345 (int).
    expect(videoBody[ParamKeys.seed], 12345);
    // В out (input тела POST /v1/media) есть 'seed': 12345.
    final videoInput =
        ParameterTranslator.toPolzaMediaInput('тест', videoBody, isVideo: true);
    expect(videoInput['seed'], 12345);

    // Тот же путь для картинки.
    final imageSpec = ModelParameters(
      aspectRatios: const <String>['1:1', '16:9'],
      type: 'image',
      confidence: 'catalog',
    );
    final pImg = UniversalParams.fromRaw(<String, dynamic>{
      ParamKeys.aspectRatio: '1:1',
      ParamKeys.seed: 12345,
    }, useControllerFallback: false);
    final imageBody = ParameterTranslator.toImageBody(pImg, imageSpec);
    expect(imageBody[ParamKeys.seed], 12345);
    final imageInput = ParameterTranslator.toPolzaMediaInput(
      'тест',
      imageBody,
      isVideo: false,
    );
    expect(imageInput['seed'], 12345);
  });

  test('M1-T-SEED-EMPTY: без seed ключа «seed» нет в теле и в input',
      () async {
    final spec = _omniCatalog();
    final p = UniversalParams.fromRaw(<String, dynamic>{
      ParamKeys.aspectRatio: '16:9',
      ParamKeys.duration: 8,
    }, useControllerFallback: false);
    final body = ParameterTranslator.toVideoBody(p, spec);
    expect(body.containsKey(ParamKeys.seed), isFalse);
    final input =
        ParameterTranslator.toPolzaMediaInput('тест', body, isVideo: true);
    expect(input.containsKey('seed'), isFalse);
  });

  testWidgets('M1-T-PREFILL: поля предзаполняются каталогом без override',
      (tester) async {
    await _openSheet(
      tester,
      _omniCatalog(),
      ratios: const <String>['16:9', '9:16', 'auto'],
      resolutions: const <String>['360p', '720p', '1080p', '4k'],
      durationRange: DurationRange(min: 3, max: 15),
    );
    // Предзаполнение из каталога (Omni).
    expect(find.text('16:9, 9:16, auto'), findsOneWidget);
    expect(find.text('3-15'), findsOneWidget);
    expect(find.text('360p, 720p, 1080p, 4k'), findsOneWidget);
    // Seed пуст, когда не задан.
    final seedField = tester.widget<TextField>(
      find.byKey(const ValueKey('m1_seed_field')),
    );
    expect(seedField.controller!.text, isEmpty);
  });

  testWidgets('M1-T-PER-FIELD-CHIPS: чипсы по каждому полю из каталога',
      (tester) async {
    // Модель с дискретными длительностями: у каждого поля есть чипсы.
    final discrete = ModelParameters(
      aspectRatios: const <String>[
        '1:1', '16:9', '9:16', '3:2', '2:3', '4:3', '3:4',
      ],
      durations: DurationRange(discrete: <int>[5, 10]),
      resolutions: const <String>['1K', '2K', '4K'],
      sizes: const <String>['1024x1024', '1792x1024'],
      qualities: const <String>['low', 'medium', 'high'],
      type: 'image',
      confidence: 'catalog',
    );
    await _openSheet(
      tester,
      discrete,
      ratios: discrete.aspectRatios,
      durations: const <int>[5, 10],
      resolutions: discrete.resolutions,
      sizes: discrete.sizes,
      qualities: discrete.qualities,
    );
    // Чипсы присутствуют у КАЖДОГО поля.
    expect(find.text('3:4'), findsOneWidget);
    expect(find.text('10'), findsOneWidget);
    expect(find.text('4K'), findsOneWidget);
    expect(find.text('1024x1024'), findsOneWidget);
    expect(find.text('high'), findsOneWidget);
    // Тап по чипсу заполняет поле этим значением: '3:4' встречается
    // в чипсе и в значении поля.
    await tester.tap(find.text('3:4'));
    await tester.pumpAndSettle();
    expect(find.text('3:4'), findsNWidgets(2));
    // Тап по чипсу длительности '10' заполняет поле длительностей.
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    expect(find.text('10'), findsNWidgets(2));

    // M1-fix-tests-heal1: закрываем первый лист ПЕРЕД открытием
    // второго. pumpWidget в _openSheet обновляет тот же
    // MaterialApp/Navigator (Widget.canUpdate — состояние State
    // сохраняется), поэтому открытая шторка переживает замену дерева:
    // второй showModalBottomSheet открывался поверх первой шторки, и
    // её чипс «5» находился finder'ом и ломал findsNothing ниже.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();

    // Модель с диапазоном длительностей (Omni 3-15): чипсов длительностей
    // нет, вместо них подсказка «от 3 до 15 с».
    final flux = ModelParameters(
      aspectRatios: const <String>['1:1', '16:9'],
      resolutions: const <String>['1K', '2K'],
      type: 'image',
      confidence: 'catalog',
    );
    await _openSheet(
      tester,
      _omniCatalog(),
      ratios: _omniCatalog().aspectRatios,
      resolutions: _omniCatalog().resolutions,
      durationRange: DurationRange(min: 3, max: 15),
    );
    expect(find.text('от 3 до 15 с'), findsOneWidget);
    // Дискретных чипсов длительности у диапазонной модели нет.
    expect(find.text('5'), findsNothing);
    expect(find.text('10'), findsNothing);
    // Пустой список каталога для поля — чипсов нет (проверка на sizes
    // у Omni: чипс '1024x1024' нет).
    expect(find.text('1024x1024'), findsNothing);
    expect(flux.aspectRatios, isNotEmpty); // use: каталог изображения
  });
}
