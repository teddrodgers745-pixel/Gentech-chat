// Copyright (c) 2026 Minkail. All rights reserved.

// U1-fix-viewer-and-test: приёмочные живые тесты остатка задачи U1.
//
// U1-T-PINCH-CANCEL    — щипок в ChatScreen, у которого один из двух
//   пальцев получает PointerCancelEvent (системный жест, перехват
//   долгого нажатия): состояние жеста сбрасывается ЦЕЛИКОМ, оставшийся
//   палец больше не «доносит» щипок, размер шрифта не меняется от
//   одного пальца, ListView возвращается к ClampingScrollPhysics и
//   свободно скроллится;
// U1-T-PINCH-LIFECYCLE — уход приложения в paused посреди щипка
//   (up/cancel не доставляется) сбрасывает жест целиком; после
//   возврата в resumed скролл работает штатно;
// U1-T-VIEWER-CANCEL   — PointerCancelEvent во FullscreenImageViewer не
//   «залипает» (_activePointers == 0, _multiTouch == false — проверяется
//   поведенчески): последующий двойной тап штатно зумит до 2.0x, и
//   multi-touch-сессия, прерванная cancel, тоже не портит двойной тап;
// U1-T-FONT-CLAMP      — settings.setFontSize гарантирует
//   .clamp(12.0, 30.0) и не уведомляет слушателей при неизменном значении;
// U1-T-GREEN           — весь набор зелёный в CI (flutter test).
//
// Фикс щипка в chat_screen.dart (evidence 3, HEAD ab7e812) НЕ
// переделывается — эти тесты фиксируют уже работающее поведение. Новая
// правка — только onPointerCancel во вьюере и кламп в setFontSize.
//
// HEAL1 (CI run 46898225561, flutter analyze --no-fatal-infos):
// - импорты gestures.dart и services.dart удалены — все используемые
//   элементы (PointerDownEvent/Move/Up/Cancel и пр.) предоставляются
//   импортом material.dart (Listener в widgets экспортирует типы
//   PointerEvent), анализатор помечал импорты как unnecessary_import,
//   а --no-fatal-infos роняет сборку даже на info;
// - неиспользуемая локальная переменная center удалена (unused_local_
//   variable): события двойного тапа идут по фиксированным координатам
//   (400,300) мимо Finder'ов;
// - SharedPreferences.setMockInitialValues принимает Map<String, Object>
//   в текущей версии shared_preferences: <String, dynamic>{} заменён на
//   <String, Object>{} (argument_type_not_assignable, 2 места).
//
// HEAL2 (CI run 46898714780) — сохранённые части:
// - GoogleFonts.config.allowRuntimeFetching = false: эти тесты — первые
//   в наборе, которые накачивают ChatScreen целиком (AppBar использует
//   fontStyle(..., weight: FontWeight.w600) — вариант шрифта без
//   weight-варианта в ассетах). Сеть в виджет-тестах заглушена binding'ом
//   (HTTP 400 на всё), попытка догрузки шрифта кидала необработанное
//   исключение «Failed to load font ...». Тот же паттерн-предохранитель,
//   что уже применяется в g1/g2 тестах; продакшен-код не меняется.
//
// FIX2 (CI run 46901246383, шаг Run tests, U1-T-PINCH-LIFECYCLE):
// пайп жизненного цикла через WidgetsBinding.
// handleAppLifecycleStateChanged (подход HEAL2) удалён ПОЛНОСТЬЮ — он
// хрупок структурно: в дереве чата есть AppLifecycleListener, чей
// didChangeAppLifecycleState валидирует машину состояний ассертами,
// зависящими от версии фреймворка (flutter 3.35,
// app_lifecycle_listener.dart, строка 257: «previousState == null ||
// AppLifecycleState.hidden» — ЛЮБАЯ последовательность возврата, где
// перед resumed стоит не hidden, роняет ассерт; последовательность
// HEAL2 paused → inactive → resumed не проходит). Латать ту же строку
// в третий раз нельзя — хрупкость устранена структурно: paused и
// resumed доставляются СОСТОЯНИЮ чата НАПРЯМУЮ через
// chatState.didChangeAppLifecycleState(...) — это ровно публичный
// протокол WidgetsBindingObserver, который биндинг вызывает в
// продакшене, т.е. поведение ChatScreen проверяется честно, а ассерты
// машины состояний фреймворка из теста исключены. Стартовый guard
// «lifecycleState == null → resumed» удалён вместе с пайпом:
// биндинговые события жизненного цикла в тесте не отправляются вовсе.
// Сами проверки теста не изменились: сброс щипка после paused
// (ClampingScrollPhysics, «призрачный» палец не меняет шрифт) и
// штатный скролл после resumed.
//
// HEAL3 (CI run 46908989903, шаг Analyze Code):
// строка комментария FIX2, начинающаяся с «dart:257:», распознаётся
// сканером Dart как ПОПЫТКА language version override
// (invalid_language_version_override: «The Dart language version
// override number must begin with '@dart'»). Путь файла в комментарии
// переформулирован так, чтобы «dart» не стоял в начале строки
// комментария и не сопровождался двоеточием. Смысл комментария и код
// не изменены.
//
// FIX3 / U1-fix3-scroll-check (CI run 46909501087, шаг Run tests,
// U1-T-PINCH-CANCEL и U1-T-PINCH-LIFECYCLE — обе проверки
// «Expected: a value greater than <0.0> / Actual: <0.0>»):
// проверка свободного скролла после сброса щипка переведена с сырых
// указательных событий (PointerDown/Move/Up через
// tester.binding.handlePointerEvent) на штатный для widget-тестов
// механизм `tester.drag`. Сырые события Listener щипка видят
// исправно, но жестовая арена Scrollable их как drag НЕ принимает —
// список не сдвигался и pixels оставался 0.0 независимо от продакшен-
// кода (сама физика ClampingScrollPhysics в шагах выше подтверждена).
// `tester.drag` использует TestGesture с корректными метками времени,
// который арена принимает штатно. pumpAndSettle по-прежнему не
// используется (в дереве чата постоянные анимации): после drag
// баллистика ClampingScrollPhysics завершается явной прокачкой
// времени. Диагностический предохранитель перед drag —
// maxScrollExtent > 0: если список не имеет прокручиваемого
// диапазона, ошибка падения сразу объяснима. Сами ожидания прежние:
// pixels > before (список реально проскроллился); проверки физики и
// шрифта выше не изменены.
//
// Импорты боевых файлов относительные: все файлы lib/ импортируют друг
// друга относительными путями, поэтому относительный импорт из test/
// сохраняет единую идентичность библиотек (один graph, одни синглтоны
// settings/store).
// ignore_for_file: avoid_relative_lib_imports

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/chat_screen.dart';
import '../lib/widgets/fullscreen_image_viewer.dart';
import '../lib/widgets/message_view.dart';

/// Сбрасывает глобальное состояние между тестами: AppSettings и ChatStore —
/// синглтоны библиотеки, живущие дольше одного теста.
void _resetGlobals() {
  store.chats.clear();
  store.current = null;
  settings.fontSizeN.value = 17;
}

/// Сеет чат с сообщениями: Listener щипка рендерится только при непустом
/// списке сообщений (ChatScreen._messages), поэтому Given тестов U1 —
/// «в ChatScreen есть сообщения».
void _seedChatMessages(int count) {
  final chat = store.createChat();
  for (int i = 0; i < count; i++) {
    chat.messages.add(ChatMessage(
      id: newId(),
      role: i.isEven ? 'user' : 'assistant',
      content:
          'Сообщение ${i + 1}: ${'проверочный текст для высоты списка ' * 6}',
    ));
  }
}

/// Поднимает ChatScreen с чистым состоянием (UniqueKey форсирует полный
/// remount: без ключа pumpWidget переиспользовал бы State прошлого теста).
/// pumpAndSettle не используется: в дереве чата есть постоянные анимации,
/// поэтому даём асинхронной инициализации несколько явных pump.
Future<void> _pumpChat(WidgetTester tester) async {
  await tester.pumpWidget(KeyedSubtree(
    key: UniqueKey(),
    child: const MaterialApp(home: ChatScreen()),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

/// ListView списка сообщений: якорится на MessageView, чтобы не попасть
/// в другие ListView (панель ввода и т.п.).
Finder _messagesListView() {
  return find
      .ancestor(
        of: find.byType(MessageView),
        matching: find.byType(ListView),
      )
      .first;
}

/// Отправляет сырой указательный вебинт в дерево: идентичен живому вводу
/// для Listener (raw-события до жёстовой арены), даёт полный контроль над
/// pointer id и timeStamp (для распознавания двойного тапа во вьюере).
/// После FIX3 используется ТОЛЬКО для щипка и вьюера — скролл списка
/// выполняется штатным tester.drag (см. FIX3 в шапке файла).
void _pointer(WidgetTester tester, PointerEvent event) {
  tester.binding.handlePointerEvent(event);
}

void main() {
  // Шрифты в виджет-тестах не догружаются из сети (ChatScreen
  // накачивается целиком — AppBar с fontStyle weight-вариантом; сеть
  // заглушена binding'ом, HTTP 400). Тот же паттерн-предохранитель, что
  // в test/g1_video_player_test.dart и test/g2_media_references_test.dart.
  GoogleFonts.config.allowRuntimeFetching = false;

  testWidgets('U1-T-VIEWER-CANCEL: cancel не залипает, двойной тап зумит 2.0x',
      (WidgetTester tester) async {
    await tester.pumpWidget(KeyedSubtree(
      key: UniqueKey(),
      child: const MaterialApp(
        home: FullscreenImageViewer(
          child: ColoredBox(color: Color(0xFF3366CC)),
        ),
      ),
    ));
    await tester.pump();

    final Finder viewerFinder =
        find.byKey(const ValueKey('fullscreen_image_viewer'));
    double scale() => tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!
        .value
        .getMaxScaleOnAxis();

    // Сценарий 1 (по таблице приёмки): одиночное касание отменено
    // системным жестом, затем двойной тап.
    _pointer(tester, const PointerDownEvent(
      pointer: 41,
      position: Offset(0, 0),
      timeStamp: Duration(milliseconds: 900),
    ));
    await tester.pump();
    _pointer(tester, const PointerCancelEvent(pointer: 41));
    await tester.pump();

    // Воспроизводим двойной тап сырыми событиями с явными timeStamp:
    // пауза между тапами 70 мс (kDoubleTapMinTime <= 70 <= kDoubleTapTimeout).
    _pointer(tester, const PointerDownEvent(
      pointer: 42,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 1000),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    _pointer(tester, const PointerUpEvent(
      pointer: 42,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 1050),
    ));
    await tester.pump(const Duration(milliseconds: 70));
    _pointer(tester, const PointerDownEvent(
      pointer: 43,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 1120),
    ));
    await tester.pump(const Duration(milliseconds: 60));
    _pointer(tester, const PointerUpEvent(
      pointer: 43,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 1180),
    ));
    // Анимация зума 220 мс завершается — читаем финальный масштаб.
    await tester.pump(const Duration(milliseconds: 300));
    expect(scale(), closeTo(2.0, 0.01));

    // Сценарий 2: multi-touch-сессия (два пальца), прерванная cancel —
    // именно на ней _multiTouch залипал в true до фикса. Повторный
    // двойной тап возвращает к fit и затем снова зумит до 2.0x.
    _pointer(tester, const PointerDownEvent(
      pointer: 51,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 2000),
    ));
    await tester.pump();
    _pointer(tester, const PointerDownEvent(
      pointer: 52,
      position: Offset(400, 330),
      timeStamp: Duration(milliseconds: 2010),
    ));
    await tester.pump();
    _pointer(tester, const PointerCancelEvent(pointer: 51));
    _pointer(tester, const PointerCancelEvent(pointer: 52));
    await tester.pump();

    _pointer(tester, const PointerDownEvent(
      pointer: 53,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 3000),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    _pointer(tester, const PointerUpEvent(
      pointer: 53,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 3050),
    ));
    await tester.pump(const Duration(milliseconds: 70));
    _pointer(tester, const PointerDownEvent(
      pointer: 54,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 3120),
    ));
    await tester.pump(const Duration(milliseconds: 60));
    _pointer(tester, const PointerUpEvent(
      pointer: 54,
      position: Offset(400, 300),
      timeStamp: Duration(milliseconds: 3180),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    // Из 2.0x двойной тап возвращает к fit: сессия чиста.
    expect(scale(), closeTo(1.0, 0.01));
  });

  test('U1-T-FONT-CLAMP: setFontSize клампит 12.0..30.0 и молчит при неизменном значении',
      () {
    settings.setFontSize(99);
    expect(settings.fontSizeN.value, 30.0);
    settings.setFontSize(1);
    expect(settings.fontSizeN.value, 12.0);
    settings.setFontSize(25.5);
    expect(settings.fontSizeN.value, 25.5);

    var notifications = 0;
    void listener() => notifications++;
    settings.fontSizeN.addListener(listener);
    settings.setFontSize(25.5); // значение не изменилось — перестроек нет
    expect(notifications, 0);
    settings.fontSizeN.removeListener(listener);

    settings.setFontSize(17);
  });

  testWidgets(
      'U1-T-PINCH-CANCEL: PointerCancelEvent сбрасывает щипок целиком, '
      'один палец не меняет шрифт и не блокирует скролл', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _resetGlobals();
    _seedChatMessages(18);
    await _pumpChat(tester);

    final Finder listFinder = _messagesListView();
    const double baseline = 17;
    expect(settings.fontSizeN.value, baseline);

    // 1) Два пальца (расстояние 120 > 20) — щипок активен: физика списка
    //    NeverScrollable, шрифт меняется разведением пальцев.
    _pointer(tester, const PointerDownEvent(
      pointer: 11, position: Offset(100, 300),
    ));
    _pointer(tester, const PointerDownEvent(
      pointer: 12, position: Offset(100, 420),
    ));
    await tester.pump();
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<NeverScrollableScrollPhysics>(),
    );

    _pointer(tester, const PointerMoveEvent(
      pointer: 12, position: Offset(100, 480),
    ));
    await tester.pump();
    // 17 * (180 / 120) = 25.5 — щипок работает, пока оба пальца живы.
    expect(settings.fontSizeN.value, closeTo(25.5, 0.001));

    // 2) Системный жест отменяет второй палец: _up видит
    //    PointerCancelEvent и сбрасывает состояние щипка целиком.
    _pointer(tester, const PointerCancelEvent(pointer: 12));
    await tester.pump();
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<ClampingScrollPhysics>(),
    );

    // 3) «Призрачного» указателя больше нет: движение ОДНОГО пальца не
    //    меняет размер шрифта.
    _pointer(tester, const PointerMoveEvent(
      pointer: 11, position: Offset(100, 200),
    ));
    await tester.pump();
    expect(settings.fontSizeN.value, closeTo(25.5, 0.001));

    _pointer(tester, const PointerUpEvent(
      pointer: 11, position: Offset(100, 200),
    ));
    await tester.pump();

    // 4) ListView свободно скроллится одним пальцем (ClampingScrollPhysics).
    //    FIX3: скролл выполняется штатным tester.drag — сырые события
    //    жестовая арена Scrollable как drag не принимает. После drag
    //    баллистика завершается явной прокачкой времени (pumpAndSettle
    //    нельзя — постоянные анимации в дереве чата).
    final ScrollableState scrollable = tester.state<ScrollableState>(
      find
          .descendant(of: listFinder, matching: find.byType(Scrollable))
          .first,
    );
    // Диагностический предохранитель: список действительно имеет
    // прокручиваемый диапазон — иначе ошибка скролла объяснима сразу.
    expect(scrollable.position.maxScrollExtent, greaterThan(0.0));
    final double before = scrollable.position.pixels;
    await tester.drag(listFinder, const Offset(0, -120));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(scrollable.position.pixels, greaterThan(before));
  });

  testWidgets(
      'U1-T-PINCH-LIFECYCLE: paused посреди щипка сбрасывает жест, '
      'после resumed скролл работает штатно', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _resetGlobals();
    _seedChatMessages(12);
    await _pumpChat(tester);

    final Finder listFinder = _messagesListView();

    // Начат жест двумя пальцами (_pinching == true).
    _pointer(tester, const PointerDownEvent(
      pointer: 31, position: Offset(100, 300),
    ));
    _pointer(tester, const PointerDownEvent(
      pointer: 32, position: Offset(100, 420),
    ));
    await tester.pump();
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<NeverScrollableScrollPhysics>(),
    );

    // FIX2: жизненный цикл доставляется СОСТОЯНИЮ чата напрямую.
    // didChangeAppLifecycleState — публичный метод примеси
    // WidgetsBindingObserver у _ChatScreenState; именно его вызывает
    // биндинг в продакшене. Тяжёлая прокачка через
    // WidgetsBinding.handleAppLifecycleStateChanged убрана: в дереве
    // есть AppLifecycleListener, чьи ассерты машины состояний зависят
    // от версии фреймворка (3.35 — уронили тест на возврате в resumed,
    // третья правка той же строки невозможна). Тестируем ПОВЕДЕНИЕ
    // ChatScreen, а не ассерты фреймворка.
    final dynamic chatState = tester.state(find.byType(ChatScreen));

    // Приложение уходит в фон: Android/iOS не доставляет up/cancel —
    // didChangeAppLifecycleState(paused) обязан сбросить _pts и _pinching.
    chatState.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump();
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<ClampingScrollPhysics>(),
    );
    // «Призрачный» указатель очищен: движение не меняет шрифт.
    _pointer(tester, const PointerMoveEvent(
      pointer: 31, position: Offset(100, 520),
    ));
    await tester.pump();
    expect(settings.fontSizeN.value, 17);

    // Возврат в чат (resumed): скролл работает штатно.
    chatState.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.widget<ListView>(listFinder).physics,
      isA<ClampingScrollPhysics>(),
    );
    // FIX3: скролл после resumed — штатным tester.drag (сырые события
    // жестовая арена Scrollable как drag не принимает). После drag
    // баллистика завершается явной прокачкой времени (pumpAndSettle
    // нельзя — постоянные анимации в дереве чата).
    final ScrollableState scrollable = tester.state<ScrollableState>(
      find
          .descendant(of: listFinder, matching: find.byType(Scrollable))
          .first,
    );
    // Диагностический предохранитель: список действительно имеет
    // прокручиваемый диапазон — иначе ошибка скролла объяснима сразу.
    expect(scrollable.position.maxScrollExtent, greaterThan(0.0));
    final double before = scrollable.position.pixels;
    await tester.drag(listFinder, const Offset(0, -120));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(scrollable.position.pixels, greaterThan(before));
  });
}
