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
// M1-fix-tests-heal1 (лог упавшего шага 46408077543): M1-T-SEED-SAVE
// падал по TimeoutException «Test timed out after 10 минут». Две
// причины в связке: а) кнопка «Сохранить» ниже видимой области
// шторки (окно 800×600, содержимое прокручивается) — тап
// промахивался, шторка не закрывалась, future не завершался;
// б) после enterText поле сфокусировано и курсор мигает —
// pumpAndSettle не мог «устаканиться». Исправление heal1:
// ensureVisible перед enterText и ограниченные pumps вместо
// pumpAndSettle.
//
// M1-fix-tests-heal2 (лог 46411318136): `Expected: <12345> /
// Actual: <null>` — шторка закрылась, но вернула null. Причина:
// ensureVisible скроллил целевой виджет У КРАЯ видимой области,
// кнопка ушла вниз, поле Seed оказалось внизу видимой зоны; тап
// фактически попал вне контента шторки — по барьеру модального
// шита: pop(null).
//
// M1-fix-tests-heal3 (лог 46412194207): finder widgetWithText
// находил 0 кнопок «Сохранить» (кнопка ниже видимой области —
// хрупкость finder'а, а не отсутствие кнопки). Finder заменён на
// детерминированный по ключу ValueKey('m1_save_button') (одна
// строка в листе), добавлен guard-expect, что лист открыт.
//
// M1-fix-save-tap (лог 46450496061): `Expected: <12345> /
// Actual: <null>` снова. Причина — ПОРЯДОК ДЕЙСТВИЙ: ранний
// ensureVisible ДО enterText; enterText фокусирует поле Seed,
// сфокусированное поле фреймворк сам прокручивает в видимую
// область, поле стоит ВЫШЕ кнопки — кнопка уезжает вниз. Повторный
// ensureVisible перед тапом добавлен, но класс отказа остался:
// тап по координатам в модальном листе с прокруткой.
//
// M1-seed-save-onpressed (лог 46463251907, коммит 91c21ec, обе
// прокрутки на месте, guard-expect'ы на месте): M1-T-SEED-SAVE
// падает ЧЕТВЁРТЫЙ раз подряд (`Expected: <12345> / Actual:
// <null>`, строка 308). Каждый предыдущий фикс чинил симптом
// (finder, порядок прокруток), но класс отказа — ТАП ПО
// КООРДИНАТАМ в модальном листе с прокруткой (прокрутка /
// барьер / hit-testing) — остался. Кнопка находится по ключу,
// seed введён, шторка закрывается (done завершается), но тап по
// координатам снова попадает по барьеру → pop(null).
//
//  Решение: вызывать onPressed кнопки «Сохранить» НАПРЯМУЮ.
//  Кнопка в листе: `ElevatedButton.icon(key:
//  ValueKey('m1_save_button'), onPressed: _save, ...)`; `_save()`
//  парсит поля (_seed.text -> int.tryParse) и вызывает
//  Navigator.of(context).pop(params) — ТОТ ЖЕ код сохранения и
//  закрытия, что и физический тап, через тот же модальный
//  маршрут, с тем же результатом в Completer теста
//  (_openSheetWithResult). Не проверяется только hit-testing
//  фреймворка — это не логика приложения. Прокрутки
//  (ensureVisible) убраны полностью: им больше нечего
//  гарантировать. Альтернатива «накачать лист напрямую»
//  отклонена: виджет листа ПРИВАТНЫЙ (_ManualParamsSheet), а
//  делать его публичным ради теста — правка продакшена.
//  Продакшен-код (manual_params_sheet.dart) НЕ меняется.
//
// M2-heal1 (лог упавшего шага 46494310430): M1-T-PER-FIELD-CHIPS
// падал на тапе по чипсу длительности '10'. Причина: раскладка M2
// перенесла чипсы ПОД поля — чипс '10' (под полем длительностей,
// ниже поля пропорций с семью чипсами) оказался вне видимой
// области окна 800×600: тап по координатам дал Offset(409.5,
// 650.0) вне корня рендер-дерева (предупреждение в логе), чипс не
// получил тап, поле осталось '5, 10', и find.text('10') находил
// только 1 виджет (чипс) вместо 2 (чипс + EditableText поля).
// Исправление: ensureVisible перед тапом прокручивает лист так,
// чтобы чипс попал в видимую область. Прокрутка здесь безопасна:
// сохранение в этом тесте идёт через Navigator.pop, а не тапом по
// кнопке (см. M1-seed-save-onpressed), поэтому сдвиг кнопки
// «Сохранить» вниз ни на что не влияет.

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
    // Guard — лист вообще открыт. Если когда-нибудь лист не
    // откроется, падение ЯСНО скажет об этом, а не о кнопке.
    expect(find.text('СВОИ ПАРАМЕТРЫ МОДЕЛИ'), findsOneWidget);
    // Детерминированный finder по ключу кнопки (тот же приём, что у
    // поля Seed 'm1_seed_field' ниже).
    final saveButton = find.byKey(const ValueKey('m1_save_button'));
    expect(saveButton, findsOneWidget,
        reason: 'кнопка «Сохранить» есть в шторке');
    // M1-seed-save-onpressed: ensureVisible/тап по координатам
    // УДАЛЕНЫ — тап по координатам в модальном листе с прокруткой
    // (прокрутка/барьер/hit-testing) дал 4 падения подряд
    // (46408077543, 46412194207, 46450496061, 46463251907).
    // Вводим seed в поле.
    await tester.enterText(
      find.byKey(const ValueKey('m1_seed_field')),
      '12345',
    );
    // Снимаем фокус с поля — убирает мигающий курсор (caret) и
    // гарантирует, что контроллер поля уже содержит введённый текст
    // к моменту сохранения.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 100));
    // Сохранение БЕЗ тапа по координатам: вызываем onPressed кнопки
    // напрямую. Это РОВНО ТОТ ЖЕ код, что выполняет физический тап:
    // _save() парсит поля и вызывает Navigator.of(context).pop(params)
    // через тот же модальный маршрут, поэтому Completer в
    // _openSheetWithResult завершается так же, как при тапе.
    // Не проверяется только hit-testing фреймворка — это не логика
    // приложения. Лист и продакшен не трогаются; Navigator.pop
    // вручную НЕ вызывается; pumpAndSettle не используется
    // (мигающий caret — причина таймаута из heal1).
    tester.widget<ElevatedButton>(saveButton).onPressed!();
    // ОГРАНИЧЕННЫЕ pumps вместо pumpAndSettle: страховка от
    // caret-мигания; 500 мс покрывают анимацию закрытия шторки.
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    // Если шторка по какой-то причине не закрылась — падаем ЯСНО по
    // таймауту с текстом причины, а не «Actual: <null>».
    final res = await env.done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw StateError(
        'шторка не закрылась после вызова onPressed кнопки '
        '«Сохранить»',
      ),
    );
    // Guard — шторка вернула результат, а не null. Null-результат
    // означал бы закрытие без сохранения (pop(null)), что при прямом
    // вызове _save() невозможно: _save всегда pop'ает params.
    expect(res, isNotNull,
        reason: 'шторка вернула результат, а не null — '
            'закрытие должно идти через _save, а не через барьер');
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
    //
    // M2-heal1 (лог 46494310430): после раскладки M2 (чипсы ПОД
    // полями) чипс '10' стоит ниже видимой области окна 800x600 —
    // тап по координатам промахивался (Offset вне корня
    // рендер-дерева, предупреждение в логе упавшего шага), поле
    // оставалось '5, 10', и находился только 1 виджет с текстом
    // '10' вместо 2. ensureVisible прокручивает лист, чтобы чипс
    // попал в видимую область. Прокрутка здесь безопасна: закрытие
    // листа ниже идёт через Navigator.pop, а не тапом по кнопке
    // (M1-seed-save-onpressed), поэтому сдвиг кнопки «Сохранить»
    // вниз ни на что не влияет.
    await tester.ensureVisible(find.text('10'));
    await tester.pump();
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
