// Copyright (c) 2026 Minkail. All rights reserved.
//
// Тесты задачи M2-sheet-layout-hints-and-chips:
//  - M2-T-LAYOUT-ORDER: раскладка «Поле → чипсы под полем» — чипсы
//    каждого параметра строго МЕЖДУ своим полем и следующим полем;
//  - M2-T-EMPTY-HELPER: у полей без чипсов и без каталог-подсказки —
//    честный helperText, а не hint, маскирующийся под пресет модели;
//  - M2-T-CHIP-TOGGLE: подсветка/тап по токенам списка — первый тап
//    ставит ровно value (контракт M1-T-PER-FIELD-CHIPS сохранён),
//    повторный тап по тому же чипсу возвращает полный список каталога;
//  - M2-T-RESET: кнопка «Сбросить к значениям каталога» восстанавливает
//    все поля из catalogDefaults и очищает Seed;
//  - M2-T-M1-KEPT: ключи m1_seed_field / m1_save_button сохранены.
//
// Приём «нажать кнопку напрямую» (onPressed!) взят из M1-fix-tests:
// тап по координатам в прокручиваемом модальном листе ненадёжен
// (прокрутка/барьер/hit-testing), а логика приложения — в onPressed.
//
// M2-heal1 (лог упавшего шага 46494310430): M2-T-LAYOUT-ORDER падал
// на `find.byIcon(Icons.check_rounded), findsNWidgets(2)` — finder
// находил 3 иконки: две чипс-иконки (size 15) ПЛЮС иконка кнопки
// «Сохранить» (Icons.check_rounded, size: 20; кнопка есть в дереве
// независимо от прокрутки — find.byIcon не зависит от hit-testing).
// Исправление: finder уточнён по размеру чипс-иконки (15) — ровно
// тот виджет, который рисует подсветку чипсов.
//
// M3-pure-catalog-reset-and-seed-heal1 (лог CI run 46858371916, шаг
// Run tests): M2-T-EMPTY-HELPER падал — строки «Нет в каталоге модели —
// свободный ввод» в листе больше нет. M3 заменил общую подсказку полей
// «Размеры» и «Качество» на честные специализированные: у size в Polza
// Media API поля нет («...в Polza Media API не отправляется»), а
// произвольное quality модель может не принять («...модель может не
// принять значение») — это и проверяет зелёный M3-T-SIZE-QUALITY-HINTS.
// Ожидание теста обновлено на новые подсказки: смысл проверки
// («честная подсказка вместо псевдопресета») не изменился.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  WidgetTester tester, {
  ModelParameters? initial,
  ModelParameters? catalogDefaults,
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
              catalogDefaults: catalogDefaults,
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

/// Ищет TextField листа по его labelText (единственный надёжный
/// якорь: подпись «висит» на рамке поля и не совпадает с чипсами).
TextField _fieldByLabel(WidgetTester tester, String label) {
  return tester.widgetList<TextField>(find.byType(TextField)).firstWhere(
        (f) => f.decoration?.labelText == label,
        orElse: () => throw StateError('поле «$label» не найдено в листе'),
      );
}

/// Чипс значения: только Text-виджет с точным data (EditableText поля
/// не совпадает — его строка это весь список, а не одно значение).
Finder _chip(String value) =>
    find.byWidgetPredicate((w) => w is Text && w.data == value);

/// Иконка подсветки чипса: Icons.check_rounded размера 15 (в чипсах).
/// Голый find.byIcon недостаточен: иконка кнопки «Сохранить» — тот же
/// Icons.check_rounded, но size 20 (M2-heal1, лог 46494310430).
Finder _chipCheckIcon() => find.byWidgetPredicate(
      (w) => w is Icon && w.icon == Icons.check_rounded && w.size == 15,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('M2-T-LAYOUT-ORDER: чипсы строго под своим полем',
      (tester) async {
    await _openSheet(
      tester,
      initial: ModelParameters(
        aspectRatios: const <String>['16:9', '9:16', 'auto'],
        type: 'video',
        confidence: 'catalog',
      ),
      ratios: const <String>['16:9', '9:16'],
      resolutions: const <String>['720p', '1080p'],
    );
    final ratiosField = _fieldByLabel(tester, 'Пропорции');
    final resField = _fieldByLabel(tester, 'Разрешения');
    final chip169 = find.text('16:9');
    expect(chip169, findsOneWidget);
    // Подсветка честная по токенам: поле со списком '16:9, 9:16, auto'
    // подсвечивает оба чипса каталога (16:9 и 9:16), а не «никакой».
    // M2-heal1: finder уточнён до чипс-иконок (size 15) — иначе
    // находится и иконка кнопки «Сохранить» (тот же символ, size 20).
    expect(_chipCheckIcon(), findsNWidgets(2));
    final ratiosTop = tester.getTopLeft(find.byWidget(ratiosField)).dy;
    final chipTop = tester.getTopLeft(chip169).dy;
    final chipBottom = tester.getBottomRight(chip169).dy;
    final resTop = tester.getTopLeft(find.byWidget(resField)).dy;
    expect(chipTop, greaterThan(ratiosTop),
        reason: 'чипсы «16:9» стоят НИЖЕ своего поля «Пропорции»');
    expect(chipBottom, lessThan(resTop),
        reason: 'чипсы «16:9» стоят ВЫШЕ следующего поля «Разрешения»');
  });

  testWidgets('M2-T-EMPTY-HELPER: честный helperText при пустом каталоге',
      (tester) async {
    // Модель без qualities и sizes: чипсов нет и каталог-подсказки
    // нет; у длительностей — диапазон с подсказкой «от 3 до 15 с».
    // M3-pure-catalog-reset-and-seed: у «Размеров» и «Качества» теперь
    // СВОИ честные подсказки вместо общей строки — поле size в Polza
    // Media API не отправляется, а произвольное quality модель может
    // не принять. Прежней общей строки «Нет в каталоге модели —
    // свободный ввод» в этом сценарии больше нет.
    await _openSheet(
      tester,
      initial: ModelParameters(
        aspectRatios: const <String>['16:9', '9:16'],
        durations: DurationRange(min: 3, max: 15),
        resolutions: const <String>['720p'],
        type: 'video',
        confidence: 'catalog',
      ),
      ratios: const <String>['16:9', '9:16'],
      durationRange: DurationRange(min: 3, max: 15),
      resolutions: const <String>['720p'],
    );
    // «Размеры»: честная причина — size в Polza Media API не уходит.
    expect(find.textContaining('Polza Media API'), findsOneWidget);
    // «Качество»: честная причина — модель может не принять значение.
    expect(find.textContaining('модель может не принять'), findsOneWidget);
    // Общей строки-фоллбэка в этом сценарии нет (у обоих полей свои
    // специализированные подсказки).
    expect(find.text('Нет в каталоге модели — свободный ввод'),
        findsNothing);
    final quality = _fieldByLabel(tester, 'Качество');
    expect(quality.decoration?.hintText, 'например: high');
    // Прежнего «псевдопресета» «low, medium, high» в листе нет.
    expect(find.text('low, medium, high'), findsNothing);
  });

  testWidgets('M2-T-CHIP-TOGGLE: повторный тап возвращает список каталога',
      (tester) async {
    await _openSheet(
      tester,
      initial: ModelParameters(
        aspectRatios: const <String>['16:9', '9:16', 'auto'],
        type: 'video',
        confidence: 'catalog',
      ),
      ratios: const <String>['16:9', '9:16', 'auto'],
    );
    final ratiosCtrl = _fieldByLabel(tester, 'Пропорции').controller!;
    expect(ratiosCtrl.text, '16:9, 9:16, auto');
    // Первый тап по чипсу при предзаполненном списке: в поле ровно
    // value (контракт M1-T-PER-FIELD-CHIPS сохранён).
    await tester.tap(_chip('9:16'));
    await tester.pumpAndSettle();
    expect(ratiosCtrl.text, '9:16');
    // Повторный тап по ТОМУ ЖЕ чипсу — полный список каталога.
    await tester.tap(_chip('9:16'));
    await tester.pumpAndSettle();
    expect(ratiosCtrl.text, '16:9, 9:16, auto');
  });

  testWidgets('M2-T-RESET: кнопка сброса возвращает каталог и чистит Seed',
      (tester) async {
    await _openSheet(
      tester,
      initial: ModelParameters(
        aspectRatios: const <String>['1:1'],
        resolutions: const <String>['720p'],
        qualities: const <String>['high'],
        type: 'video',
        confidence: 'catalog',
      ),
      catalogDefaults: ModelParameters(
        aspectRatios: const <String>['16:9', '9:16'],
        durations: DurationRange(min: 3, max: 15),
        resolutions: const <String>['720p', '1080p'],
        qualities: const <String>['high'],
        type: 'video',
        confidence: 'catalog',
      ),
      ratios: const <String>['16:9', '9:16'],
      durationRange: DurationRange(min: 3, max: 15),
      resolutions: const <String>['720p', '1080p'],
      qualities: const <String>['high'],
    );
    // Контроллеры — поля состояния шторки, ссылки не меняются между
    // rebuild'ами: по ним и проверяем результат сброса.
    final ratiosCtrl = _fieldByLabel(tester, 'Пропорции').controller!;
    final resCtrl = _fieldByLabel(tester, 'Разрешения').controller!;
    final qualCtrl = _fieldByLabel(tester, 'Качество').controller!;
    final durCtrl =
        _fieldByLabel(tester, 'Длительности (для видео)').controller!;
    final seedCtrl = tester
        .widget<TextField>(find.byKey(const ValueKey('m1_seed_field')))
        .controller!;
    // Пользователь меняет поля и вводит Seed: 999.
    await tester.enterText(
      find.descendant(
        of: find.byWidget(_fieldByLabel(tester, 'Пропорции')),
        matching: find.byType(EditableText),
      ),
      '1:1',
    );
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('m1_seed_field')), '999');
    await tester.pump();
    expect(ratiosCtrl.text, '1:1');
    expect(seedCtrl.text, '999');
    // Сброс: нажимаем кнопку напрямую (тот же onPressed, что и тап;
    // тап по координатам в прокручиваемом модальном листе ненадёжен —
    // M1-fix-tests).
    tester
        .widget<TextButton>(
            find.byKey(const ValueKey('m2_reset_catalog_button')))
        .onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ratiosCtrl.text, '16:9, 9:16');
    expect(resCtrl.text, '720p, 1080p');
    expect(durCtrl.text, '3-15');
    expect(qualCtrl.text, 'high');
    expect(seedCtrl.text, '');
  });

  testWidgets('M2-T-M1-KEPT: ключи m1_seed_field/m1_save_button сохранены',
      (tester) async {
    await _openSheet(
      tester,
      initial: _omniCatalog(),
      ratios: _omniCatalog().aspectRatios,
      resolutions: _omniCatalog().resolutions,
    );
    expect(find.byKey(const ValueKey('m1_seed_field')), findsOneWidget);
    expect(find.byKey(const ValueKey('m1_save_button')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('m2_reset_catalog_button')), findsOneWidget);
  });
}
