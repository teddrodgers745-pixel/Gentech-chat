// L8-select-all-white: живой тест на недопустимость бледной (дефолтной)
// заливки экрана при «Выбрать всё» в чате.
//
// Симптом (живой тест 2026-12-06, скриншот 34202): при «Select all» в
// SelectionArea чата весь экран становился бело-бледным — каждый
// выделенный параграф красился СИСТЕМНЫМ дефолтным цветом выделения
// (DefaultSelectionStyle/TextSelectionTheme: полупрозрачный бледно-серый
// или бледно-зелёный), а явный цвет выделения в приложении не задавался.
// Фикс: MessageView задаёт явный DefaultSelectionStyle с цветом палитры
// (акцент с малой альфой) — фон экрана не «белеет», выделение и копирование
// работают (см. lib/widgets/message_view.dart).
//
// L8-select-all-white-heal1 (лог CI run 48156568448, шаг 9 Analyze Code:
// все три error — ТОЛЬКО в ЭТОМ файле, до Run tests дело не дошло;
// продакшен-правка MessageView ошибок анализатора не имеет):
//  1) undefined_function 'newId' (44:26): newId тесту из импортированной
//     библиотеки models недоступен. Идентификатор сообщения поведению
//     теста не важен — фиксированная строка; ставший ненужным импорт
//     удалён (правило неиспользуемых импортов).
//  2) undefined_method 'getSelectedContent' (102:28) и 'copy' (108:12):
//     во Flutter 3.35 у SelectableRegionState нет getSelectedContent
//     (удалён из SDK) и нет метода copy. Копирование теперь выполняется
//     тем же методом, который вызывает системное контекстное меню
//     SelectionArea — copySelection(SelectionChangedCause.toolbar)
//     (метод TextSelectionDelegate, реализуемый SelectableRegionState);
//     результат проверяется по буферу обмена, канал 'flutter/platform' замокан.
//  3) deprecated 'opacity' (84:34) — info, --no-fatal-infos не роняет;
//     строка не менялась.
//  Сопутствующая защита среды для живого исполнения (Run tests):
//  - GoogleFonts.config.allowRuntimeFetching = false в setUp —
//    MessageView с непустым контентом рендерит текст через fontStyle
//    (theme.dart -> google_fonts), без флага тест висел бы на сетевой
//    загрузке шрифта (тот же приём, что в зелёном
//    l7_composer_chips_icons_test);
//  - поиск явного DefaultSelectionStyle сделан адресным
//    (find.descendant внутри MessageView): MaterialApp может
//    устанавливать СВОЙ системный DefaultSelectionStyle выше сообщения —
//    проверяем именно стиль СООБЩЕНИЯ, введённый фиксом. До фикса в
//    поддереве MessageView стиля нет (0 найдено) — тест по-прежнему
//    падает до фикса (L8-T-REPRO).
//
// L8-select-all-white-heal2 (лог CI run 48158060228, шаг 10 Run tests,
// падение — L8-T-REPRO: «Expected: exactly one matching candidate /
// Actual: Found 5 widgets ... DefaultSelectionStyle descending from
// MessageView»): рантайм содержит в поддереве сообщения НЕСКОЛЬКО
// экземпляров DefaultSelectionStyle (на CI — пять). Внешний (первый по
// обходу) — обёртка, введённая фиксом: MessageView.build оборачивает
// ТЕЛО сообщения, всё остальное — его потомки; остальные экземпляры
// добавляют вложенные виджеты. Поведение до фикса не меняется: без
// фикса в поддереве экземпляров нет (0 найдено) — тест по-прежнему
// падает до фикса (L8-T-REPRO). Проверка уточнена: наличие стиля в
// поддереве (findsWidgets) вместо «ровно один», а проверяемым виджетом
// берётся внешний по обходу экземпляр — именно он задан фиксом.
//
// L8-fix-runtests (лог CI run 48159372933, шаг 10 Run tests: ровно ОДИН
// падающий тест — L8-T-COPY, итог «+250 -1: Some tests failed»; L8-T-REPRO
// после heal2 ЗЕЛЁНЫЙ, пинч U1 зелёный). Причина L8-T-COPY — исключение
// ДО expect'ов, на строке
//   tester.state<SelectableRegionState>(find.byType(SelectionArea).first)
//tester.state<T>() приводит element.state к T через `as T` и в рантайме
// бросает TypeError: у виджета SelectionArea СОБСТВЕННОЕ состояние
// SelectionAreaState (State<SelectionArea>) — во Flutter 3.35.7
// (SDK CI: stable-3.35.7) SelectionArea.createState() => SelectionAreaState(),
// а SelectableRegionState — это состояние ВНУТРЕННЕГО SelectableRegion,
// который SelectionArea строит в build. Поэтому приведение
// «SelectionAreaState -> SelectableRegionState» невозможно в принципе;
// тест падал детерминированно во всех прогонах (в run 48158060228 это
// и был «второй падающий тест», не видимый в присланной части лога).
// Фикс: движок выделения берётся по его НАСТОЯЩЕМУ типу —
//   find.byType(SelectableRegion)
// (у SelectableRegion createState() возвращает ровно SelectableRegionState).
// Действия (selectAll/copySelection с cause toolbar — те же методы
// TextSelectionDelegate, что вызывает системное контекстное меню:
// фреймворковые handleSelectAll/handleCopy вызывают
// delegate.selectAll/copySelection(SelectionChangedCause.toolbar)),
// замоканный буфер обмена и оба expect'а НЕ менялись; тест не ослаблен.
//
// Существующий пинч-тест test/u1_chat_pinch_and_viewer_cancel_test.dart
// остаётся зелёным: поведение пинча (U1) этим фиксом не затронуто
// (L8-T-PINCH-KEPT) — Listener и физика скролла не менялись.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

/// Замоканный буфер обмена: copySelection пишет выделение через
/// Clipboard.setData на канале SystemChannels.platform
/// ('flutter/platform'). Читается напрямую из замыкания в setUp.
String? _clipboardText;

/// Хост, повторяющий структуру чата: SelectionArea вокруг списка
/// сообщений — ровно как в lib/screens/chat_screen.dart (_messages).
Widget _host(Widget messageView) {
  return MaterialApp(
    home: Scaffold(
      body: SelectionArea(
        child: ListView(
          children: <Widget>[messageView],
        ),
      ),
    ),
  );
}

/// Сообщение ассистента. Идентификатор поведению теста не важен
/// (heal1 п.1: newId из тестового окружения недостижим — см. шапку).
Future<ChatMessage> _assistantMessage(String text) async {
  return ChatMessage(id: 'l8_assistant_msg', role: 'assistant', content: text);
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // MessageView с непустым контентом рендерит текст через fontStyle
    // (theme.dart -> google_fonts): в виджет-тестах шрифты из сети не
    // догружаются — иначе тест висит на загрузке шрифта.
    GoogleFonts.config.allowRuntimeFetching = false;
    _clipboardText = null;
    // Канал буфера обмена: фиксируем Clipboard.setData (его выполняет
    // copySelection), getData не требуется проверками этого файла.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments;
        if (args is Map) {
          _clipboardText = args['text'] as String?;
        }
        return null;
      }
      return null;
    });
  });

  tearDown(() {
    GoogleFonts.config.allowRuntimeFetching = true;
  });

  // L8-T-REPRO: при «Выбрать всё» фон остаётся прежним. Проверяем,
  // что у сообщения чата задан ЯВНЫЙ цвет выделения, отличающийся от
  // системного дефолта, и что он не бледно-белый.
  // ПАДАЮЩИЙ ASSERT ДО ФИКСА: первый expect ниже — find по
  // DefaultSelectionStyle в поддереве MessageView — до фикса виджета
  // нет (0 найдено), тест падает здесь.
  testWidgets('L8-T-REPRO: явный цвет выделения сообщения (нет бледного дефолта)',
      (WidgetTester tester) async {
    final message = await _assistantMessage('Текст ответа модели');
    await tester.pumpWidget(_host(MessageView(message: message)));
    await tester.pumpAndSettle();

    // (1) Фикс подключён: явный DefaultSelectionStyle в поддереве
    // MessageView. Поиск адресный (heal1): MaterialApp может ставить
    // свой системный DefaultSelectionStyle ВЫШЕ сообщения — проверяем
    // именно стиль сообщения, введённый фиксом.
    //
    // heal2: рантайм содержит в поддереве НЕСКОЛЬКО экземпляров
    // DefaultSelectionStyle (5 на CI run 48158060228) — внешний (первый
    // по обходу) ввёл фикс MessageView.build, остальные добавляют
    // вложенные виджеты. Проверяем НАЛИЧИЕ стиля в поддереве
    // (findsWidgets), а не «ровно один».
    final styleFinder = find.descendant(
      of: find.byType(MessageView),
      matching: find.byWidgetPredicate(
        (Widget w) => w is DefaultSelectionStyle,
      ),
    );
    expect(styleFinder, findsWidgets,
        reason: 'до фикса бледный дефолтный цвет выделения использовался '
            'повсюду — явного стиля выделения в сообщении не было');

    // (2) Цвет выделения отличен от системного дефолта (вне обёртки:
    // SelectionArea — родитель сообщения, его стиль — системный).
    final outerCtx = tester.element(find.byType(SelectionArea).first);
    final outerColor = DefaultSelectionStyle.of(outerCtx).selectionColor;
    // Внешний (самый верхний) DefaultSelectionStyle поддерева —
    // именно его ввёл фикс: MessageView.build оборачивает ТЕЛО
    // сообщения, всё остальное — его потомки.
    final style = tester.widgetList<DefaultSelectionStyle>(styleFinder).first;
    expect(style.selectionColor, isNotNull);
    expect(style.selectionColor, isNot(equals(outerColor)),
        reason: 'цвет выделения не должен быть системным дефолтом, '
            'дающим бело-бледную заливку при «Выбрать всё»');

    // (3) Не «бело-бледный»: цвет не белый и малопрозрачный.
    expect(style.selectionColor, isNot(equals(Colors.white)));
    expect(style.selectionColor!.opacity, lessThanOrEqualTo(0.25));
  });

  // L8-T-COPY: «Выбрать всё» выделяет текст сообщения, выделение
  // копируется в буфер — само выделение после фикса работает.
  testWidgets('L8-T-COPY: выделение всего сообщения и копирование',
      (WidgetTester tester) async {
    const text = 'Текст для копирования при выделении всего';
    final message = await _assistantMessage(text);
    await tester.pumpWidget(_host(MessageView(message: message)));
    await tester.pumpAndSettle();

    // Состояние движка выделения: L8-fix-runtests (CI run 48159372933,
    // единственный падающий тест — L8-T-COPY): прежний доступ
    // tester.state<SelectableRegionState>(find.byType(SelectionArea))
    // бросал TypeError ДО любого expect: у SelectionArea собственное
    // состояние SelectionAreaState (State<SelectionArea>), а
    // SelectableRegionState — состояние ВНУТРЕННЕГО SelectableRegion,
    // который SelectionArea строит в build (SDK 3.35.7: у
    // SelectableRegion createState() возвращает ровно
    // SelectableRegionState). Берём состояние по настоящему типу
    // движка; сами действия и проверки ниже не менялись.
    final region = tester.state<SelectableRegionState>(
      find.byType(SelectableRegion).first,
    );
    region.selectAll(SelectionChangedCause.toolbar);
    await tester.pump();

    // Копирование — тот же метод, который вызывает системное
    // контекстное меню SelectionArea: copySelection
    // (TextSelectionDelegate, реализуемый SelectableRegionState).
    // heal1: прежние region.getSelectedContent() и region.copy() во
    // Flutter 3.35 не существуют (undefined_method, CI 48156568448).
    // Буфер обмена замокан в setUp — проверка детерминированная.
    region.copySelection(SelectionChangedCause.toolbar);
    await tester.pump();
    await tester.pump();

    expect(_clipboardText, isNotNull,
        reason: 'после «Выбрать всё» и копирования буфер обмена '
            'не должен быть пустым');
    expect(_clipboardText, contains(text),
        reason: 'в буфер обмена попал именно текст сообщения');
  });
}
