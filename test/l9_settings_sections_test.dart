// Copyright (c) 2026 Minkail. All rights reserved.

// L9-settings-sections: живой тест визуального разделения секций
// настроек и полноты карточек OAuth (Polza / RouterAI).
//
// L10-oauth-account-metrics обновил контракт UI: внешние заголовки
// провайдеров, бейдж «OAuth 2.0 PKCE» и плитки «Статус»/«Ключ» удалены,
// вместо них в обеих карточках показываются «Баланс» и «Лимит».
//
// L9-T-SECTIONS: Polza и RouterAI — отдельные карточки с видимым
//                 зазором, без внешних заголовков-дублей.
// L9-T-OAUTH-CARD: карточка RouterAI показывает имя провайдера,
//                  «Баланс»/«Лимит»/«Войдите» и действие входа.
// L9-T-ACTIONS-KEPT: действия авторизации сохранены — правка меняет
//                    только отображение.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/screens/settings_screen.dart';

/// L9-fix-runtests: кнопка с надписью [text] — FilledButton или его
/// подкласс (в бою используется FilledButton.icon → _FilledButtonWithIcon).
/// find.widgetWithText(FilledButton, ...) не находит .icon-кнопки:
/// find.byType матчит runtimeType точно. Предикат `is FilledButton`
/// матчит и базовый класс, и его подклассы.
Finder filledButtonWithText(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate(
        (Widget w) => w is FilledButton,
        description: 'is FilledButton (или подкласс .icon-варианта)',
      ),
    );

void main() {
  // G1-паттерн (см. theme.dart fontStyle): в тестовом процессе запрещаем
  // runtime-догрузку Google Fonts — иначе сетевые исключения роняют тест.
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() {
    // Чистый пользователь: ни Polza, ни RouterAI не подключены —
    // карточки рендерятся в unsigned-состоянии без OAuth-сессий
    // и без сетевых запросов (refreshAccountStatus не вызывается).
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  /// Больший viewport: обе карточки подключений видны одновременно,
  /// ленивый ListView успевает построить верхние секции.
  void useTallViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> pumpSettings(WidgetTester tester) async {
    useTallViewport(tester);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // L66-settings-sections: карточки подключений живут в разделе
    // «Подключения» хаба настроек.
    await tester.tap(
      find.byKey(const ValueKey<String>('settings_section_connections')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// Эмуляция прокрутки из acceptance-таблицы: лёгкий drag вверх
  /// не должен разрушить структуру секций.
  Future<void> scrollUp(WidgetTester tester, double dy) async {
    final list = find.byType(ListView);
    expect(list, findsWidgets);
    await tester.drag(list.first, Offset(0, -dy));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('L9-T-SECTIONS: Polza и RouterAI — отдельные карточки '
      'с видимым зазором и без внешних заголовков', (tester) async {
    await pumpSettings(tester);

    final polzaCard = find.byKey(const ValueKey<String>('polza_auth_card'));
    final routeraiCard =
        find.byKey(const ValueKey<String>('routerai_auth_card'));
    expect(polzaCard, findsOneWidget);
    expect(routeraiCard, findsOneWidget);

    // L10-oauth-account-metrics: отдельных заголовков над OAuth больше нет.
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_polza')),
      findsNothing,
      reason: 'внешний заголовок Polza над карточкой удалён',
    );
    expect(
      find.byKey(const ValueKey<String>('settings_section_header_routerai')),
      findsNothing,
      reason: 'внешний заголовок RouterAI над карточкой удалён',
    );
    expect(find.text('POLZA AI'), findsNothing);
    expect(find.text('ROUTERAI'), findsNothing);

    // Карточки идут в правильном порядке и разнесены по вертикали.
    final polzaTop = tester.getTopLeft(polzaCard).dy;
    final routeraiTop = tester.getTopLeft(routeraiCard).dy;
    expect(polzaTop, lessThan(routeraiTop));
    expect(routeraiTop - polzaTop, greaterThan(120.0),
        reason: 'между карточками секций должен быть видимый зазор');

    // Прокрутка не разрушает разделение: обе карточки на месте.
    await scrollUp(tester, 120);
    expect(polzaCard, findsOneWidget);
    expect(routeraiCard, findsOneWidget);
    expect(tester.getTopLeft(polzaCard).dy,
        lessThan(tester.getTopLeft(routeraiCard).dy));
  });

  testWidgets('L9-T-OAUTH-CARD: карточка RouterAI показывает имя, баланс, '
      'лимит и действие — не пустой блок', (tester) async {
    await pumpSettings(tester);

    final card =
        find.byKey(const ValueKey<String>('routerai_auth_card'));
    expect(card, findsOneWidget);

    // Имя провайдера сохранено ВНУТРИ карточки.
    expect(
      find.descendant(of: card, matching: find.text('RouterAI')),
      findsOneWidget,
    );

    // L10-oauth-account-metrics: баланс и лимит вместо статуса и ключа.
    expect(
      find.descendant(of: card, matching: find.text('Баланс')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('Лимит')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('Войдите')),
      findsNWidgets(2),
      reason: 'до входа оба значения — «Войдите»',
    );

    // Удалённые элементы больше не появляются.
    expect(
      find.descendant(of: card, matching: find.text('OAuth 2.0 PKCE')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('Статус')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('Ключ')),
      findsNothing,
    );

    // Действие входа доступно прямо из карточки.
    final loginButton = filledButtonWithText('Войти через RouterAI');
    expect(loginButton, findsOneWidget);
  });

  testWidgets('L9-T-ACTIONS-KEPT: действия авторизации сохранены — '
      'правка меняет только отображение', (tester) async {
    await pumpSettings(tester);

    // Кнопки входа присутствуют, включены и остались привязанными
    // к исходным обработчикам.
    final routeraiLogin = filledButtonWithText('Войти через RouterAI');
    expect(routeraiLogin, findsOneWidget);
    expect(tester.widget<FilledButton>(routeraiLogin).onPressed,
        isNotNull, reason: 'кнопка входа RouterAI должна оставаться рабочей');

    final polzaLogin = filledButtonWithText('Войти через Polza');
    expect(polzaLogin, findsOneWidget);
    expect(tester.widget<FilledButton>(polzaLogin).onPressed, isNotNull,
        reason: 'кнопка входа Polza должна оставаться рабочей');

    // После перестройки (прокрутки) действия не потерялись.
    await scrollUp(tester, 120);
    final routeraiLoginAfterScroll = filledButtonWithText('Войти через RouterAI');
    expect(routeraiLoginAfterScroll, findsOneWidget);
    expect(
      tester.widget<FilledButton>(routeraiLoginAfterScroll).onPressed,
      isNotNull,
    );
  });
}
