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
//     10 минут». Две причины в связке:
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
//  Реальная причина Actual: <null>: тап по ТЕКСТУ внутри
//  ElevatedButton.icon валиден и нажимает кнопку, но ensureVisible +
//  enterText + pump оставили фокус/анимацию неустоявшимися, и тап
//  фактически попал вне контента шторки — по барьеру модального
//  шита: pop(null), done завершился с null-результатом,
//  `res?.seed` == null.
//
//  Итог heal2: гарантированно (а) вводим seed в поле Seed, (б) снимаем
//  фокус с поля перед тапом (устраняет caret-мигание), (в) тапаем
//  по виджету кнопки с `warnIfMissed: false` и падаем ЯСНО по
//  таймауту 30 с, если шторка не закрылась.
//
// M1-fix-tests-heal3 (лог упавшего шага 46412194207, единственное
// падение — M1-T-SEED-SAVE на строке 221:
// `Expected: exactly one matching candidate / Actual: _AncestorWidgetFinder:
// Found 0 widgets with type "ElevatedButton" that are ancestors of widgets
// with text "Сохранить"`; остальные 5 тестов файла и 121 тест набора
// зелёные — реализация seed/prefill/чипсов не трогается):
//
//  Кнопка в дереве ЕСТЬ (manual_params_sheet.dart, безусловный рендер
//  ElevatedButton.icon с label 'Сохранить'). widgetWithText находит 0,
//  потому что кнопка стоит ниже видимой области шторки в окне теста
//  800×600 — это хрупкость finder'а, а не отсутствие кнопки. Два
//  предыдущих хила правили СИМПТОМЫ вокруг finder'а. Теперь finder
//  заменён на ДЕТЕРМИНИРОВАННЫЙ: кнопке в листе дан ключ
//  ValueKey('m1_save_button') (одна строка в production-коде,
//  поведение кнопки не меняется), тест ищет её по key — тем же
//  приёмом, что и поле Seed ('m1_seed_field'). Перед поиском кнопки
//  добавлен guard-expect, что лист вообще открыт («СВОИ ПАРАМЕТРЫ
//  МОДЕЛИ»), чтобы при незакрывшемся/неоткрывшемся листе падение
//  говорило об этом ясно. Остальной поток heal2 сохранён:
//  ensureVisible ДО ввода seed, enterText по ключу поля, снятие
//  фокуса до тапа, тап с warnIfMissed:false, ограниченные pumps
//  вместо pumpAndSettle, ожидание done с таймаутом 30 с.
//
// M1-fix-save-tap (лог упавшего шага 46450496061, commit 4e07c77,
// единственное падение — M1-T-SEED-SAVE, `Expected: <12345> /
// Actual: <null>` на строке 253; finder по key СРАБОТАЛ — тест
// дошёл до expect, значит кнопка нашлась, ensureVisible отработал,
// seed введён, тап выполнен, шторка закрылась без 30-секундного
// таймаута — но вернула результат БЕЗ seed; остальные 5 тестов
// файла и 126 тестов набора зелёные — реализация и лист НЕ ТРОГАЮТСЯ):
//
//  Причина — ПОРЯДОК ДЕЙСТВИЙ в теле теста: ранний
//  `ensureVisible(saveButton)` стоит ДО `enterText`. enterText
//  фокусирует поле Seed, и сфокусированное поле фреймворк сам
//  прокручивает в видимую область (scroll-into-view caret'а).
//  Поле Seed стоит ВЫШЕ кнопки «Сохранить», поэтому кнопка
//  УЕЗЖАЕТ обратно вниз из видимой области. Дальше unfocus +
//  pump(100 мс) и `tap(saveButton, warnIfMissed: false)`: координаты
//  тапа берутся по ТЕКУЩЕМУ положению кнопки — она уже вне видимой
//  области, тап попадает по БАРЬЕРУ модального шита → Navigator.pop(null)
//  → done завершается с null → `res?.seed` == null.
//  Это НЕ пустое поле: enterText пишет в контроллер синхронно,
//  _parse() читает `_seed.text.trim()` и предзаполненные каталогом
//  чипсы дают не-null params в любом случае — если бы тап попал по
//  кнопке, `res.seed` был бы 12345. Пустой seed при закрытой шторке
//  = тап по барьеру.
//
//  Исправление: ПОВТОРНАЯ прокрутка кнопки в видимую область
//  НЕПОСРЕДСТВЕННО перед тапом — после enterText и после снятия
//  фокуса: `ensureVisible(saveButton)` + pump(300 мс), и только
//  потом `tap`. Ранний ensureVisible (до enterText) сохранён — он
//  не мешает, но именно поздний гарантирует видимость кнопки В
//  МОМЕНТ тапа. Finder не меняется (byKey работает), лист не
//  меняется, Navigator.pop вручную не вызывается, pumpAndSettle
//  не возвращается (мигающий caret — причина таймаута из heal1).
//  Дополнительно добавлен guard-expect `res != null` перед
//  проверкой seed, чтобы два режима отказа (тап по барьеру → null
//  vs. пустой seed) различались с первого взгляда.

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
    // M1-fix-tests-heal3: guard — лист вообще открыт. Если когда-нибудь
    // лист не откроется, падение ЯСНО скажет об этом, а не о кнопке.
    expect(find.text('СВОИ ПАРАМЕТРЫ МОДЕЛИ'), findsOneWidget);
    // M1-fix-tests-heal3: детерминированный finder по ключу кнопки.
    // widgetWithText на кнопке ниже видимой области шторки хрупок
    // (0 совпадений в логе run 46412194207 при живой кнопке); ключ в
    // листе — одна строка, поведение кнопки не меняется. Тот же
    // приём, что у поля Seed ('m1_seed_field') ниже.
    final saveButton = find.byKey(const ValueKey('m1_save_button'));
    expect(saveButton, findsOneWidget,
        reason: 'кнопка «Сохранить» есть в шторке');
    // Ранний ensureVisible (heal1) — оставлен как есть: он не мешает,
    // но именно ПОЗДНИЙ ensureVisible непосредственно перед тапом
    // гарантирует видимость кнопки в момент тапа (см. ниже).
    await tester.ensureVisible(saveButton);
    await tester.pump(const Duration(milliseconds: 300));
    // Прокрутка могла показать кнопку у края: поле Seed стоит ВЫШЕ
    // кнопки и после этой прокрутки тоже может быть частично скрыто;
    // enterText через tester работает с виджетом по finder'у
    // независимо от видимости (эмуляция клавиатуры не требует
    // видимости). Вводим seed.
    await tester.enterText(
      find.byKey(const ValueKey('m1_seed_field')),
      '12345',
    );
    // Снимаем фокус с поля — убирает мигающий курсор (caret) и
    // гарантирует, что контроллер поля уже содержит введённый текст
    // к моменту тапа по «Сохранить».
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 100));
    // M1-fix-save-tap: enterText выше сфокусировал поле Seed, и
    // сфокусированное поле фреймворк сам прокрутил в видимую область —
    // поле стоит ВЫШЕ кнопки, поэтому кнопка «Сохранить» уехала
    // обратно вниз из видимой области (лог run 46450496061: тап
    // попал по барьеру шита → pop(null) → res?.seed == null).
    // Повторно прокручиваем кнопку в видимую область НЕПОСРЕДСТВЕННО
    // перед тапом — теперь координаты тапа берутся по видимому
    // положению кнопки, а не по её положению за пределами области.
    await tester.ensureVisible(saveButton);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(saveButton, warnIfMissed: false);
    // ОГРАНИЧЕННЫЕ pumps вместо pumpAndSettle (heal1): страховка от
    // caret-мигания; 500 мс покрывают анимацию закрытия шторки.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    // Если тап всё же промахнулся и шторка не закрылась — падаем
    // ЯСНО по таймауту с текстом причины, а не «Actual: <null>».
    final res = await env.done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw StateError(
        'шторка не закрылась после тапа по «Сохранить» — '
        'тап промахнулся',
      ),
    );
    // M1-fix-save-tap: guard — шторка вернула результат, а не null.
    // Два режима отказа различаются с первого взгляда: null-результат
    // означает тап по барьеру (pop(null)), а не пустое поле.
    expect(res, isNotNull,
        reason: 'шторка вернула результат, а не null — '
            'тап не должен попасть по барьеру');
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
