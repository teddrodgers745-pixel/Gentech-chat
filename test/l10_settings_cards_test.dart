// Copyright (c) 2026 Minkail. All rights reserved.

// L10-settings-cards: живой тест карточного оформления разделов настроек.
//
// L10-CARDS-T-THEMES: в светлой и тёмной палитрах разделы различимы
//                     карточками (контур, тень, оттенок), текст читаем,
//                     тема не меняется.
// L10-CARDS-T-NARROW: на узком экране и при увеличенном шрифте нет
//                     overflow, все элементы доступны прокруткой.
// L10-CARDS-T-KEEP:   переключатели работают как до правки — значение
//                     сохраняется после переоткрытия экрана.
// L10-CARDS-T-GREEN:  весь набор прогоняется в CI шагом Run tests.
//
// L10-settings-cards-heal1 (лог CI run 49285198282, шаг 9 Analyze Code:
// ровно два error — use_of_void_result на 137:20 и 148:20, оба в этом
// файле): в обеих точках вызывался `await settings.setPalette(...)` —
// метод возвращает void (не Future), а await void-выражения даёт
// use_of_void_result. Await снят в обеих точках; перестройка дерева
// после смены палитры по-прежнему прокачивается следующим
// `await tester.pump()`, проверяемое поведение тестов не менялось.
//
// L10-settings-cards-heal2 (лог CI run 49285550059, шаг 10 Run tests,
// два падения):
//  1) T-THEMES, строка 153: «Expected: not Color(#FFECE7DB) /
//     Actual: Color(#FFECE7DB) — оттенок карточки должен следовать
//     палитре». Цвет #FFECE7DB — это card светлой палитры: дефолтная
//     палитра приложения — светлая, поэтому «текущая» база была светлой
//     ещё до переключения, и пара «текущая база / светлая» сравнивала
//     светлую карточку с светлой (тест был новым и никогда не исполнялся:
//     предыдущий запуск падал на Analyze Code). Заявленная пара
//     «тёмная/светлая» ставится явно той же существующей настройкой
//     setPalette, что и ChoiceChip в разделе «Внешний вид».
//  2) T-NARROW, строка 186: «Found 0 widgets with type
//     "SettingsSectionCard"» — при ленивом ListView в дереве есть только
//     дети в видимой области + cacheExtent (250px); на самом дне списка
//     (хвост «Пример ответа» и подпись о щипке) карточек нет. Карточка
//     раздела проверяется у явно прокрученного раздела «ОЗВУЧКА»,
//     целиком лежащего внутри карточки (тот же helper scrollToText, что
//     использует expectInSectionCard ниже). Смысл проверки прежний:
//     карточки разделов продолжают строиться на узком экране.
//     Переполнение Row заголовков разделов из того же прогона
//     («A RenderFlex overflowed by 111 pixels on the right» у
//     settings_screen.dart:213:14) исправлено в проде: тексту заголовка
//     задана верхняя граница ширины (см. fix_notes_L10-settings-cards.md).
//
// Правка только визуальная: callbacks, состояние и навигация прежние —
// тесты это фиксируют (те же SwitchListTile и те же обработчики).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/screens/settings_screen.dart';
import '../lib/theme.dart';
import '../lib/widgets/settings_section_card.dart';

/// Относительная яркость канала (WCAG 2.x).
double _channel(double v) =>
    v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _channel(c.r) + 0.7152 * _channel(c.g) + 0.0722 * _channel(c.b);

/// Контраст по WCAG между фоном карточки и цветом текста.
double contrastRatio(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

void main() {
  // G1-паттерн (см. theme.dart fontStyle): в тестовом процессе запрещаем
  // runtime-догрузку Google Fonts — иначе сетевые исключения роняют тест.
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    // Чистый пользователь: ни одна OAuth-сессия не подключена —
    // настройки рендерятся без сетевых запросов.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// L66-settings-sections: открыть раздел хаба по ключу карточки.
  Future<void> openSection(WidgetTester tester, String name) async {
    final card = find.byKey(ValueKey<String>('settings_section_$name'));
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(card);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// Вернуться из раздела на хаб кнопкой назад в шапке.
  Future<void> backToHub(WidgetTester tester) async {
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// Прокрутка списка настроек до самого низа (ленивый ListView).
  Future<void> scrollToBottom(WidgetTester tester) async {
    final list = find.byType(ListView);
    expect(list, findsWidgets);
    for (var i = 0; i < 40; i++) {
      await tester.drag(list.first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 30));
    }
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Прокрутить до элемента, если он ещё не виден.
  Future<void> scrollToText(WidgetTester tester, String text) async {
    await tester.scrollUntilVisible(
      find.text(text),
      200,
      scrollable: find.byType(Scrollable).first,
    );
  }

  /// Элемент с надписью [text] обязан лежать внутри карточки раздела.
  Future<void> expectInSectionCard(
      WidgetTester tester, String text, String themeName) async {
    await scrollToText(tester, text);
    final card = find.ancestor(
      of: find.text(text),
      matching: find.byType(SettingsSectionCard),
    );
    expect(card, findsOneWidget,
        reason: '«$text» должен лежать внутри карточки раздела ($themeName)');
  }

  /// Проверки карточек в конкретной палитре; возвращает оттенок карточки.
  /// L66: каждая настройка проверяется в своём разделе хаба, в конце —
  /// возврат на хаб.
  Future<Color> checkCards(WidgetTester tester, String themeName) async {
    await openSection(tester, 'voice');
    expect(find.byType(SettingsSectionCard), findsWidgets,
        reason: 'разделы настроек должны быть карточками ($themeName)');
    await expectInSectionCard(tester, 'Автоозвучка ответов', themeName);
    await backToHub(tester);

    await openSection(tester, 'expenses');
    await expectInSectionCard(
        tester, 'Показывать стоимость ответов', themeName);
    await backToHub(tester);

    await openSection(tester, 'models');
    await expectInSectionCard(tester, 'Создать пресет', themeName);
    await backToHub(tester);

    await openSection(tester, 'appearance');
    await expectInSectionCard(tester, 'Шрифт текста', themeName);

    final anyCard = tester.firstWidget<SettingsSectionCard>(
      find.byType(SettingsSectionCard),
    );
    final pal = anyCard.palette;
    expect(pal.id, settings.paletteId,
        reason: 'карточка обязана брать токены из текущей палитры');

    // Текст читаем: контраст карточки и текста.
    expect(contrastRatio(pal.card, pal.text), greaterThan(4.5),
        reason: 'основной текст читаем на карточке ($themeName)');
    expect(contrastRatio(pal.card, pal.muted), greaterThan(3.0),
        reason: 'вторичный текст читаем на карточке ($themeName)');
    await backToHub(tester);
    return pal.card;
  }

  testWidgets('L10-CARDS-T-THEMES: разделы различимы карточками в светлой '
      'и тёмной палитрах, текст читаем, тема не меняется', (tester) async {
    await pumpSettings(tester);

    // Тема не меняется: открытие настроек не трогает выбранную палитру.
    final beforeId = settings.paletteId;
    expect(palettes.any((x) => x.id == beforeId), isTrue,
        reason: 'выбрана известная палитра приложения');

    // L10-settings-cards-heal2: тёмная база пары «тёмная/светлая»
    // ставится явно — дефолтная палитра приложения светлая (см. шапку,
    // п.1). Та же существующая настройка, что использует ChoiceChip.
    settings.setPalette('dark');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final darkCard = await checkCards(tester, 'тёмная');

    // Переключаем на светлую палитру существующей настройкой —
    // правка оформления не влияет на выбор темы.
    // L10-settings-cards-heal1: setPalette возвращает void — await снят.
    settings.setPalette('light');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final lightCard = await checkCards(tester, 'светлая');

    expect(settings.paletteId, 'light',
        reason: 'переключение палитры сохраняется');
    expect(darkCard, isNot(lightCard),
        reason: 'оттенок карточки должен следовать палитре');

    // Возвращаем исходную тему (heal1: await снят — метод void).
    settings.setPalette(beforeId);
    await tester.pump();
    expect(settings.paletteId, beforeId);
  });

  testWidgets('L10-CARDS-T-NARROW: узкий экран и увеличенный шрифт — '
      'нет overflow, все элементы доступны', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // L66: хаб разделов на узком экране строится без overflow, затем
    // карточка раздела проверяется в разделе «Озвучка».
    expect(
      find.byKey(const ValueKey<String>('settings_section_connections')),
      findsOneWidget,
    );
    await openSection(tester, 'voice');
    await scrollToText(tester, 'Автоозвучка ответов');
    expect(
      find.ancestor(
        of: find.text('Автоозвучка ответов'),
        matching: find.byType(SettingsSectionCard),
      ),
      findsOneWidget,
      reason: 'карточки разделов продолжают строиться на узком экране',
    );

    await backToHub(tester);
    await openSection(tester, 'appearance');
    // Прокрутить раздел до низа: любое RenderFlex-overflow упадёт
    // исключением и завалит тест.
    await scrollToBottom(tester);

    // Нижние элементы доступны прокруткой.
    expect(
      find.text('Размер текста также меняется щипком двумя пальцами '
          'прямо в чате.'),
      findsOneWidget,
    );
  });

  testWidgets('L10-CARDS-T-KEEP: переключатель сохраняется после '
      'переоткрытия экрана', (tester) async {
    await pumpSettings(tester);
    await openSection(tester, 'voice');

    await scrollToText(tester, 'Автоозвучка ответов');
    final tile = find.ancestor(
      of: find.text('Автоозвучка ответов'),
      matching: find.byType(SwitchListTile),
    );
    expect(tile, findsOneWidget);

    final before = tester.widget<SwitchListTile>(tile).value;
    await tester.tap(find.text('Автоозвучка ответов'));
    await tester.pump();

    final after = tester.widget<SwitchListTile>(tile).value;
    expect(after, isNot(before),
        reason: 'переключатель обязан работать как до правки оформления');

    // Переоткрыть экран: значение сохраняется.
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await openSection(tester, 'voice');

    final tileRe = find.ancestor(
      of: find.text('Автоозвучка ответов'),
      matching: find.byType(SwitchListTile),
    );
    expect(tileRe, findsOneWidget);
    expect(tester.widget<SwitchListTile>(tileRe).value, after,
        reason: 'значение настройки сохраняется после переоткрытия');
  });
}
