// Copyright (c) 2026 Minkail. All rights reserved.

// L9-settings-sections: живой тест визуального разделения секций
// настроек и полноты карточек OAuth (Polza / RouterAI).
//
// L9-T-SECTIONS: секции Polza и RouterAI имеют отдельные заголовки
//                 и визуальное разделение (порядок + зазор при прокрутке).
// L9-T-OAUTH-CARD: карточка RouterAI показывает имя провайдера, статус
//                  и действия (вход/выход) — не пустой блок.
// L9-T-ACTIONS-KEPT: действия авторизации сохранены — правка меняет
//                    только отображение (кнопки включены и привязаны
//                    к исходным обработчикам auth-сервисов).
//
// L9-fix-runtests (лог CI run 48166696092, шаг 10 Run tests, строки
// 147 и 159): оба падения — один и тот же хрупкий finder. В бою кнопки
// входа создаются через FilledButton.icon, а он возвращает приватный
// подкласс _FilledButtonWithIcon extends FilledButton (runtimeType
// отличается). find.byType/find.widgetWithText сравнивают runtimeType
// ТОЧНО и подклассы не матчат (док: "This does not do subclass tests"),
// поэтому кнопка с надписью «Войти через ...» не находилась, хотя была
// в дереве и работала. Поиск переведён на find.byWidgetPredicate
// (`is FilledButton`) — он матчит и базовый класс, и подклассы.
// Строгость проверок не снижена: по-прежнему требуется РОВНО одна
// FilledButton с нужной надписью и ненулевым onPressed.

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
  }

  /// Эмуляция прокрутки из acceptance-таблицы: лёгкий drag вверх
  /// не должен разрушить структуру секций.
  Future<void> scrollUp(WidgetTester tester, double dy) async {
    final list = find.byType(ListView);
    expect(list, findsWidgets);
    await tester.drag(list.first, Offset(0, -dy));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('L9-T-SECTIONS: секции Polza и RouterAI имеют отдельные '
      'заголовки и визуальное разделение', (tester) async {
    await pumpSettings(tester);

    final polzaHeader =
        find.byKey(const ValueKey<String>('settings_section_header_polza'));
    final routeraiHeader =
        find.byKey(const ValueKey<String>('settings_section_header_routerai'));
    expect(polzaHeader, findsOneWidget,
        reason: 'карточка Polza должна иметь собственный заголовок секции');
    expect(routeraiHeader, findsOneWidget,
        reason: 'карточка RouterAI должна иметь собственный заголовок секции');

    // Заголовки идут в правильном порядке и разнесены по вертикали:
    // секции не сливаются в одну сплошную карточку.
    final polzaTop = tester.getTopLeft(polzaHeader).dy;
    final routeraiTop = tester.getTopLeft(routeraiHeader).dy;
    expect(polzaTop, lessThan(routeraiTop));
    expect(routeraiTop - polzaTop, greaterThan(120.0),
        reason: 'между заголовками секций должен быть видимый зазор '
            '(карточка + отступ)');

    // Прокрутка (acceptance: «Прокрутить») не разрушает разделение:
    // после сдвига обе секции по-прежнему на месте, порядок сохранён.
    await scrollUp(tester, 120);
    expect(polzaHeader, findsOneWidget);
    expect(routeraiHeader, findsOneWidget);
    expect(tester.getTopLeft(polzaHeader).dy,
        lessThan(tester.getTopLeft(routeraiHeader).dy));

    // Обе карточки подключений физически разделены: каждая — свой
    // контейнер, а не общая поверхность.
    expect(find.byKey(const ValueKey<String>('polza_auth_card')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('routerai_auth_card')),
        findsOneWidget);
  });

  testWidgets('L9-T-OAUTH-CARD: карточка RouterAI показывает имя, статус '
      'и действия — не пустой блок', (tester) async {
    await pumpSettings(tester);

    final card =
        find.byKey(const ValueKey<String>('routerai_auth_card'));
    expect(card, findsOneWidget);

    // Имя провайдера.
    expect(
      find.descendant(
        of: card,
        matching: find.text('RouterAI'),
      ),
      findsOneWidget,
    );

    // Статус: до входа карточка обязана явно показывать состояние.
    expect(
      find.descendant(
        of: card,
        matching: find.text('Не подключено'),
      ),
      findsOneWidget,
      reason: 'бейдж статуса должен быть виден и до входа',
    );
    expect(
      find.descendant(
        of: card,
        matching: find.text('OAuth 2.0 PKCE'),
      ),
      findsOneWidget,
    );

    // Информационный ряд (статус + ключ) — карточка не выглядит бедной.
    expect(
      find.descendant(of: card, matching: find.text('Статус')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('Ключ')),
      findsOneWidget,
    );

    // Действие входа доступно прямо из карточки.
    // L9-fix-runtests: filledButtonWithText матчит и FilledButton,
    // и подкласс _FilledButtonWithIcon, который создаёт FilledButton.icon.
    final loginButton = filledButtonWithText('Войти через RouterAI');
    expect(loginButton, findsOneWidget);
  });

  testWidgets('L9-T-ACTIONS-KEPT: действия авторизации сохранены — '
      'правка меняет только отображение', (tester) async {
    await pumpSettings(tester);

    // Кнопки входа присутствуют, включены и остались привязанными
    // к исходным обработчикам (мы не трогали логику авторизации —
    // только отображение).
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
