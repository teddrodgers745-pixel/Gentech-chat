// Copyright (c) 2026 Minkail. All rights reserved.
//
// F5-image-load: повторная загрузка картинки не создаёт новую генерацию.
//
// F5-T-IMAGE-RELOAD-NO-REGEN: картинка из ImagePart.fromUrl, чей URL
// временно недоступен (как DNS-сбой 'polza.ai' в живом тесте), сначала
// показывает заглушку «Не удалось загрузить изображение» с кнопкой
// «Повторить загрузку» (виджет _RetryableNetworkImage из F1, без
// дублирования); после нажатия повторяет ЗАГРУЗКУ ТОГО ЖЕ URL —
// картинка появляется, ни одного POST (новой генерации) нет.
//
// F5-gallery-image-load-heal2: причина таймаута предыдущей версии фикстуры
// (TimeoutException после 2 минут, шаг Run tests CI-запуска 46013163126) —
// НЕ продакшн-код, а сама фикстура. Она поднимала живой HttpServer и ждала
// сеть окнами tester.runAsync внутри testWidgets. testWidgets работает в
// fake-async: фьючерсы, зависящие от реального ввода-вывода, не разрешаются
// между окнами runAsync — документированная ловушка (api.flutter.dev,
// WidgetTester.runAsync: «If your widget test hangs and you are using
// runAsync… Fake async environment is unable to resolve a future…»).
// По рекомендациям того же API («restructure your code so you do not need
// runAsync») HttpClient замокан через HttpOverrides-зону: ответы
// возвращаются мгновенно (microtask), весь путь загрузки детерминированно
// разрешается в fake-async обычными pump. Проверяемое поведение не меняется:
// первая загрузка 503 -> заглушка -> «Повторить загрузку» -> второй GET
// ТОГО ЖЕ URL -> заглушка уходит; POST = 0.
//
// F5-gallery-image-load-2: единственная ошибка анализатора после heal2 —
// prefer_const_constructors на ImagePart.fromUrl(url) ниже (flutter analyze
// в analysis_options.yaml включает этот lint, и CI падает на любом
// findings, включая info). ImagePart.fromUrl — const-конструктор,
// url — const-переменная: вызов const-оспособен. Добавлен const, сам вызов
// не изменён; ChatMessage без const — у него нет const-конструктора
// (мутабельные поля content/errorCode/...), подтверждено зелёным Analyze
// теста f5_gallery_media_test.dart с теми же не-const ChatMessage.
//
// F5-gallery-image-load-2-heal1: анализатор ругался
// «Undefined class 'StreamSubscription'» на переопределение listen в
// _MockHttpClientResponse. Причина — отсутствие импорта dart:async:
// StreamSubscription живёт в dart:async и НЕ экспортируется через
// dart:convert, dart:io или flutter/material, на которые опирался тест.
// Мок HttpClientResponse наследует Stream<List<int>> и обязан вернуть
// StreamSubscription в listen — тип нужен явно. Исправление минимальное:
// добавлен import 'dart:async'; логика теста не менялась.
//
// J5-image-viewer (добавлены тесты):
// - J5-T-DOUBLE-TAP: двойной тап в полноэкранном просмотре из чата зумит
//   до ~2x (TransformationController InteractiveViewer), повторный —
//   возвращает к fit;
// - J5-T-PINCH: pinch-зум и панорама работают, когда увеличено;
// - J5-T-NO-FLICKER: после успешной загрузки кадр удерживается (J5):
//   вытеснение кэша (imageCache.clear()) + уход с экрана и возврат НЕ
//   перезагружают картинку — счётчик GET остаётся 1, заглушки нет.
//   URL тестов различаются: удержанные кадры — статический реестр,
//   чтобы тесты не влияли друг на друга через «живой» кэш ImageCache.
//
// J5-fix-tests (по логу CI run 46272757206, HEAD ae42dbf):
// - J5-T-DOUBLE-TAP и J5-T-PINCH падали на первом же тапе: Warning
//   «would not hit test» для part_image_tap. Причина: data-URL картинка
//   декодируется ui-кодеком — это РЕАЛЬНЫЙ async, в fake-async теста он
//   не завершается; RenderImage остаётся без кадра и сжимается до нулевой
//   высоты, тап уходит мимо виджета. Добавлено окно tester.runAsync на
//   декодирование + pumpAndSettle перед тапом.
// - J5-T-NO-FLICKER падал: счётчик GET свежего _FixtureState оставался
//   пустым, потому что загрузка шла через ПЕРЕИСПОЛЬЗОВАННЫЙ
//   NetworkImage._sharedHttpClient (создаётся ОДИН РАЗ при первой сетевой
//   картинке файла, внутри HttpOverrides-зоны первого теста) со СТАРЫМ
//   состоянием фикстуры. Фикстура сделана общей на весь файл
//   (failFirstGet настраивается под сценарий, счётчики сбрасываются).
//   Декодирование кадра через runAsync нужно и здесь: удержание
//   (_holdFrame) включается только когда кадр реально пришёл.
//
// J5-fix-tests-heal1 (по логу CI run 46277981678): анализатор ругался
// unused_element_parameter — именованный параметр `failFirstGet`
// конструктора _FixtureState больше никем не передаётся: фикстура стала
// общей на файл, сценарии мутируют ПОЛЕ напрямую
// (`state..failFirstGet = false`), а не передают значение в конструктор.
// Исправление минимальное: параметр удалён, поле инициализируется значением
// по умолчанию `true` через инициализатор поля; логика тестов не менялась.
//
// J5-fix-tests-heal2 (по логу CI run 46278151832, HEAD b3f9d1e):
// J5-T-DOUBLE-TAP падал на ожидании «зум до ~2x» с фактическим 1.0.
// Причина — СИМУЛЯЦИЯ жеста, не продакшн-код: события TestGesture по
// умолчанию несут timeStamp = Duration.zero и НЕ продвигаются
// tester.pump (метки задаёт сам тест), а распознаватель двойного тапа
// FullscreenImageViewer отсекает дельту между тапами меньше
// kDoubleTapMinTime (40 мс) как «дребезг». Пара тапов с нулевыми метками
// неотличима от дребезга и корректно не распознаётся. На устройстве
// метки ставит платформа (между тапами реального двойного тапа ~100 мс),
// поэтому продакшн-код не менялся: _doubleTapAt передаёт явные
// нарастающие метки времени (up первого тапа -> down второго — 120 мс,
// внутри окна 40..300 мс).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
// F5-gallery-image-load-heal1: импорт сохранён по правилам проекта
// (не удалять существующие импорты). Сервисы (MethodChannel/мок
// path_provider) в этом тесте не используются — он не мокает платформенные
// каналы, в отличие от f1_retry_resume_test.dart, откуда импорт был скопирован.
// J5-image-viewer-heal1: lint называется `unnecessary_import` (а не
// `unused_import`) — прежнее имя в ignore-комментарии не гасило
// диагностику, и Analyze оставался жёлтым.
// ignore: unnecessary_import
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

/// Валидный 1x1 PNG для успешной (повторной) загрузки.
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// Счётчики HTTP-вызовов фикстуры: GET — по URL (проверка «тот же URL»),
/// POST — любая новая генерация обязана дать ноль.
class _FixtureState {
  /// true — первый GET отвечает 503 (сценарий F5-T-IMAGE-RELOAD-NO-REGEN);
  /// false — все GET успешны сразу (сценарий J5-T-NO-FLICKER).
  ///
  /// J5-fix-tests: поле мутируется между тестами — NetworkImage
  /// ._sharedHttpClient создаётся один раз и переиспользуется во всех
  /// тестах файла, поэтому и состояние фикстуры общее, а не своё на тест.
  /// J5-fix-tests-heal1: именованный параметр конструктора удалён — после
  /// перехода на общую фикстуру его не передаёт ни один вызов
  /// (unused_element_parameter); сценарии задают значение напрямую.
  bool failFirstGet = true;

  final List<String> gets = <String>[];
  final List<String> posts = <String>[];
}

/// HttpOverrides-зона теста: каждый НОВЫЙ HttpClient() получает мок с
/// мгновенными ответами — без реального ввода-вывода и без runAsync.
///
/// J5-fix-tests: NetworkImage._sharedHttpClient создаётся лениво при первой
/// сетевой картинке файла (в HttpOverrides-зоне этого теста) и живёт весь
/// процесс тест-файла — последующие зоны подменяют только НОВЫЕ клиенты.
/// Поэтому мок хранит состояние фикстуры ПО ССЫЛКЕ (общий экземпляр из
/// main), и все сетевые сценарии файла видят одни и те же счётчики.
class _MockHttpOverrides extends HttpOverrides {
  _MockHttpOverrides(this.state);

  final _FixtureState state;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _MockHttpClient(state);
}

/// Мок HttpClient: GET-загрузки считаются по URL; первый — 503 (как
/// DNS-сбой из живого теста, когда failFirstGet), повторные — валидный
/// PNG. Не-GET (POST) — это новая генерация/создание задачи: фиксируется,
/// проверка требует нуля.
class _MockHttpClient implements HttpClient {
  _MockHttpClient(this.state);

  final _FixtureState state;

  Future<HttpClientRequest> _open(String method, Uri url) {
    final String m = method.toUpperCase();
    if (m == 'GET') {
      state.gets.add(url.toString());
      if (state.gets.length <= 1 && state.failFirstGet) {
        return Future<HttpClientRequest>.value(
          _MockHttpClientRequest(
            _MockHttpClientResponse(503, const <int>[]),
          ),
        );
      }
      return Future<HttpClientRequest>.value(
        _MockHttpClientRequest(
          _MockHttpClientResponse(200, base64Decode(_pngBase64)),
        ),
      );
    }
    state.posts.add('$m $url');
    return Future<HttpClientRequest>.value(
      _MockHttpClientRequest(
        _MockHttpClientResponse(500, const <int>[]),
      ),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _open('GET', url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _open(method, url);

  // NetworkImage задаёт autoUncompress; остальные незадействованные члены
  // HttpClient закрываются noSuchMethod'ом (пустое поведение).
  @override
  bool get autoUncompress => false;

  @override
  set autoUncompress(bool value) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockHttpClientRequest implements HttpClientRequest {
  _MockHttpClientRequest(this.response);

  final _MockHttpClientResponse response;

  @override
  Future<HttpClientResponse> close() =>
      Future<HttpClientResponse>.value(response);

  @override
  HttpHeaders get headers => _MockHttpHeaders();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _MockHttpClientResponse(this.statusCode, this.bytes)
      : contentLength = bytes.length,
        _inner = Stream<List<int>>.fromIterable(<List<int>>[bytes]);

  @override
  final int statusCode;

  @override
  final int contentLength;

  final List<int> bytes;

  final Stream<List<int>> _inner;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _inner.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  HttpHeaders get headers => _MockHttpHeaders();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockHttpHeaders implements HttpHeaders {
  @override
  String? value(String name) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Нарастающая база меток времени двойных тапов файла (J5-fix-tests-heal2):
/// события TestGesture по умолчанию несут timeStamp = Duration.zero и НЕ
/// продвигаются tester.pump. Каждая пара тапов сдвигает «часы» на 1 с,
/// внутри пары метки идут +40 → +160 → +200 мс относительно базы.
int _doubleTapClockMs = 0;

/// Двойной тап в фиксированной точке: два down/up; между меткой up первого
/// тапа и меткой down второго — 120 мс (внутри окна
/// kDoubleTapMinTime..kDoubleTapTimeout) — распознаётся как double-tap.
/// Явные метки времени обязательны (см. J5-fix-tests-heal2 в шапке).
Future<void> _doubleTapAt(WidgetTester tester, Finder finder) async {
  final Offset center = tester.getCenter(finder);
  _doubleTapClockMs += 1000;
  final int t = _doubleTapClockMs;
  final TestGesture gesture = await tester.startGesture(center);
  await gesture.up(timeStamp: Duration(milliseconds: t + 40));
  await tester.pump(const Duration(milliseconds: 100));
  await gesture.down(center, timeStamp: Duration(milliseconds: t + 160));
  await gesture.up(timeStamp: Duration(milliseconds: t + 200));
  await tester.pump();
}

/// J5-fix-tests: декодирует data-URL картинку. Декодирование выполняет
/// ui-кодек — РЕАЛЬНЫЙ async: в fake-async теста он не завершается, кадр
/// не приходит, RenderImage остаётся нулевой высоты и тапы по картинке
/// уходят мимо виджета (падение J5-T-DOUBLE-TAP/J5-T-PINCH в CI). Под
/// runAsync реальная зона жива, кодек завершается; следующий pumpAndSettle
/// применяет кадр к раскладке.
Future<void> _decodeImages(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pumpAndSettle();
}

void main() {
  // J5-fix-tests: ОБЩАЯ фикстура файла. HttpClient для NetworkImage
  // (NetworkImage._sharedHttpClient) создаётся ОДИН РАЗ — при первой
  // сетевой картинке файла (первый тест, внутри его HttpOverrides-зоны) —
  // и переиспользуется во всех последующих тестах: повторные
  // HttpOverrides-зоны подменяют только НОВЫЕ клиенты. Мок хранит
  // состояние ПО ССЫЛКЕ, поэтому флаг «первый GET падает» и счётчики
  // настраиваются под каждый сетевой сценарий, а не создаются заново.
  final _FixtureState state = _FixtureState();

  testWidgets(
    'F5-T-IMAGE-RELOAD-NO-REGEN: «Повторить загрузку» перезапрашивает '
    'ТОТ ЖЕ URL — без новой генерации (ни одного POST)',
    (tester) async {
      const url = 'http://fixture.invalid/img.png';
      final msg = ChatMessage(
        id: 'f5-reload',
        role: 'assistant',
        // const обязателен: ImagePart.fromUrl — const-конструктор, url —
        // const-переменная; иначе prefer_const_constructors валит Analyze.
        parts: <MessagePart>[const ImagePart.fromUrl(url)],
      );

      await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(message: msg),
            ),
          ),
        ));

        // Первая загрузка «падает» (503): ждём появления заглушки ошибки.
        // Бюджет fake-времени до тапа — 1 с (< 2 с авто-повтора фикстуры):
        // проверяется именно РУЧНАЯ кнопка «Повторить загрузку».
        var errorShown = false;
        for (var i = 0; i < 10 && !errorShown; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          errorShown = find
              .text('Не удалось загрузить изображение')
              .evaluate()
              .isNotEmpty;
        }
        expect(errorShown, isTrue,
            reason: 'первая загрузка URL не удалась — показана заглушка');
        expect(find.text('Повторить загрузку'), findsOneWidget);

        await tester.tap(find.text('Повторить загрузку'));
        await tester.pump();

        // Повтор ТОГО ЖЕ URL: заглушка уходит — загрузка пошла заново,
        // картинка появляется без какой-либо новой генерации.
        var stubGone = false;
        for (var i = 0; i < 10 && !stubGone; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          stubGone = find
              .text('Не удалось загрузить изображение')
              .evaluate()
              .isEmpty;
        }
        expect(stubGone, isTrue,
            reason: 'картинка появляется после повтора загрузки '
                'без новой генерации');

        expect(state.posts, isEmpty,
            reason: 'повторная загрузка не должна создавать новую '
                'задачу генерации');
        expect(state.gets, hasLength(2),
            reason: 'загрузка выполнена дважды: исходная + повтор');
        expect(state.gets.toSet().length, 1,
            reason: 'повторяется ТОТ ЖЕ URL, а не другой источник');
      }, _MockHttpOverrides(state));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'J5-T-DOUBLE-TAP: двойной тап в полноэкранном просмотре из чата '
    'зумит до ~2x, повторный двойной тап возвращает к fit',
    (tester) async {
      const String dataUrl = 'data:image/png;base64,$_pngBase64';
      final msg = ChatMessage(
        id: 'j5-double-tap',
        role: 'assistant',
        parts: <MessagePart>[const ImagePart.fromUrl(dataUrl)],
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));

      // J5-fix-tests: ждём декодирование data-URL — без кадра картинка
      // нулевой высоты и тап по part_image_tap не попадает по виджету.
      await _decodeImages(tester);

      // Тап по картинке в чате открывает НОРМАЛЬНЫЙ полноэкранный
      // просмотр (отдельная страница, чёрный фон, InteractiveViewer).
      await tester.tap(find.byKey(const ValueKey('part_image_tap')));
      await tester.pumpAndSettle();

      // J5-image-viewer-heal1: у InteractiveViewer нет геттера `controller`
      // — переданный TransformationController читается из публичного поля
      // `transformationController` виджета.
      final TransformationController controller = tester
          .widget<InteractiveViewer>(
              find.byKey(const ValueKey('fullscreen_image_viewer')))
          .transformationController!;

      expect(controller.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01),
          reason: 'просмотр открывается с исходным масштабом (fit)');

      // Первый двойной тап — зум in до ~2x.
      await _doubleTapAt(
          tester, find.byKey(const ValueKey('fullscreen_image_double_tap')));
      await tester.pumpAndSettle();
      expect(controller.value.getMaxScaleOnAxis(), closeTo(2.0, 0.01),
          reason: 'двойной тап зумит до ~2x');

      // Повторный двойной тап — зум out к fit (масштаб 1).
      await _doubleTapAt(
          tester, find.byKey(const ValueKey('fullscreen_image_double_tap')));
      await tester.pumpAndSettle();
      expect(controller.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01),
          reason: 'повторный двойной тап возвращает к fit');
    },
  );

  testWidgets(
    'J5-T-PINCH: pinch-зум работает, панорама работает, когда увеличено',
    (tester) async {
      const String dataUrl = 'data:image/png;base64,$_pngBase64';
      final msg = ChatMessage(
        id: 'j5-pinch',
        role: 'assistant',
        parts: <MessagePart>[const ImagePart.fromUrl(dataUrl)],
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageView(message: msg),
          ),
        ),
      ));

      // J5-fix-tests: ждём декодирование data-URL — без кадра картинка
      // нулевой высоты и тап по part_image_tap не попадает по виджету.
      await _decodeImages(tester);

      await tester.tap(find.byKey(const ValueKey('part_image_tap')));
      await tester.pumpAndSettle();

      final Finder viewerFinder =
          find.byKey(const ValueKey('fullscreen_image_viewer'));
      final TransformationController controller =
          tester.widget<InteractiveViewer>(viewerFinder)
              .transformationController!;
      final Offset center = tester.getCenter(viewerFinder);

      // Pinch: разводим два пальца — зум растёт (встроенный механизм
      // InteractiveViewer, сохранили при добавлении double-tap).
      final TestGesture finger1 =
          await tester.startGesture(center - const Offset(40, 0));
      final TestGesture finger2 =
          await tester.startGesture(center + const Offset(40, 0));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await finger1.moveBy(const Offset(-20, 0));
        await finger2.moveBy(const Offset(20, 0));
        await tester.pump();
      }
      await finger1.up();
      await finger2.up();
      await tester.pumpAndSettle();

      expect(controller.value.getMaxScaleOnAxis(), greaterThan(1.5),
          reason: 'pinch-зум работает');

      // Панорама при увеличении: сдвиг одним пальцем меняет смещение
      // трансформации (перевод матрицы — элементы 3-го столбца).
      final double beforeX = controller.value.entry(0, 3);
      final double beforeY = controller.value.entry(1, 3);
      final TestGesture pan = await tester.startGesture(center);
      await pan.moveBy(const Offset(30, 10));
      await tester.pump();
      await pan.up();
      await tester.pumpAndSettle();

      expect(
        controller.value.entry(0, 3) != beforeX ||
            controller.value.entry(1, 3) != beforeY,
        isTrue,
        reason: 'панорама работает, когда картинка увеличена',
      );
    },
  );

  testWidgets(
    'J5-T-NO-FLICKER: уход на другую вкладку и возврат в чат НЕ '
    'перезагружает картинку — исчезновения на ~1с нет',
    (tester) async {
      // Отдельный URL: удержанные кадры — статический реестр, тесты в
      // одном файле не должны пересекаться через «живой» кэш.
      // J5-fix-tests: состояние фикстуры — ОБЩЕЕ на файл (мок
      // NetworkImage._sharedHttpClient переиспользуется между тестами),
      // поэтому сценарий настраивает его: все GET успешны сразу,
      // счётчики с нуля.
      state
        ..failFirstGet = false
        ..gets.clear()
        ..posts.clear();
      const url = 'http://fixture.invalid/j5-noflicker.png';
      final msg = ChatMessage(
        id: 'j5-no-flicker',
        role: 'assistant',
        parts: <MessagePart>[const ImagePart.fromUrl(url)],
      );

      await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(message: msg),
            ),
          ),
        ));

        // Первая (успешная) загрузка: ровно один GET.
        for (var i = 0; i < 30 && state.gets.isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(state.gets, hasLength(1),
            reason: 'картинка загружена один раз');

        // J5-fix-tests: декодирование кадра — реальный async (ui-кодек),
        // в fake-async не завершается. Кадр нужен, чтобы включилось
        // удержание (_holdFrame: keepAlive-хэндл + «фантомный» слушатель):
        // именно оно держит completer «живым» в ImageCache.
        await _decodeImages(tester);

        // Вытеснение из кэша — симуляция давления памяти/перестройки.
        // clear() НЕ трогает «живые» ссылки: удержанный (J5) кадр
        // остаётся доступным для повторного resolve.
        PaintingBinding.instance.imageCache.clear();

        // «Уйти на другую вкладку»: чат размонтируется.
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: Container())),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // «Вернуться в чат»: виджет пересоздаётся, картинка должна
        // появиться МГНОВЕННО из удержанного кэша — без новой загрузки.
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(message: msg),
            ),
          ),
        ));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.text('Не удалось загрузить изображение'), findsNothing,
            reason: 'картинка остаётся видимой — исчезновения на ~1с нет');
        expect(state.gets, hasLength(1),
            reason: 'кадр взят из удержанного кэша — повторной '
                'загрузки (и мерцания) нет');
      }, _MockHttpOverrides(state));
    },
  );
}
