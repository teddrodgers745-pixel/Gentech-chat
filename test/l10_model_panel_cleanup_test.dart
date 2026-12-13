// L10-model-panel-cleanup: живые тесты удаления трёх строк из панели
// моделей подключения (ConnectionModelsPanel):
//   1) строка статуса «Моделей: N · обновлено ЧЧ:ММ:СС»;
//   2) видимая подпись dropdown «Выберите модель»;
//   3) строка «Подключение: адрес».
// Функциональность не меняется: загрузка каталога, показ ошибок, выбор
// и сохранение модели, периодический таймер и кнопка «Загрузить модели»
// работают как раньше. Доступность обеспечивается семантическим именем
// dropdown (Semantics) без видимой строки.
//
// Тесты не полагаются на сеть: HttpClient подменяется через
// HttpOverrides.global (как в a6_oauth_live_refresh_test.dart),
// ответы кладёт сам тест.
//
// L10-model-panel-cleanup-fix-heal1 (лог CI run 49156515216, шаг 10 Run
// tests, падения ТОЛЬКО здесь: L10-PANEL-T-SELECT на 359:5 и
// L10-PANEL-T-REFRESH на 403:5 — оба на ОДНОМ ожидании _pumpUntilModels,
// строка 304: «список моделей не появился за 60 шагов»; T-CLEAN зелёный):
//
// Оба упавших теста падают на ПЕРВОЙ прокачке панели с подготовкой,
// В ТОЧНОСТИ идентичной зелёному T-CLEAN (та же _resetState, тот же
// enqueue, та же _pumpPanel). Единственное различие — ПОРЯДОК ТЕСТА,
// т.е. межтестовое состояние. Доказательство из лога: «[caps] polza-l10:
// моделей 2…» печатается ровно ОДИН РАЗ — на sync первого теста; у
// T-SELECT/T-REFRESH sync не завершается вовсе: запрос повисает, и ни
// завершения, ни caps-лога нет.
//
// Причина — старый тестовый паттерн HttpOverrides. Панель ходит в
// ГЛОБАЛЬНЫЙ синглтон providerCatalog (ProviderCatalogService), который
// держит свой долгоживущий HTTP-клиент, созданный ЛЕНИВО при первом sync —
// в зоне и с overrides ПЕРВОГО теста файла. Перезапись HttpOverrides.global
// в каждом тесте (новый _FakeHttpOverrides + addTearDown-null) не влияет
// на уже созданный клиент сервиса: запросы второго и третьего тестов
// уходили в фейк первого теста с ПУСТОЙ очередью ответов и молча висели
// в _closedWaiting — список моделей не появлялся. Подтверждение паттерна
// в наборе: A6-T-REFRESH-UI (панель, первый контакт с глобальным сервисом
// в своём файле-изолейте) — зелёный; повторное использование глобального
// сервиса следующими тестами с другими overrides — висит.
//
// Фикс (минимальный, строго по логу — точки падения _pumpUntilModels):
// ОДИН _FakeHttpOverrides на весь файл, установленный в setUpAll и не
// перезаписываемый между тестами. Любой HttpClient, созданный глобальным
// сервисом при первом sync, навсегда связан с общим фейком, и каждый тест
// кладёт свои ответы в очередь ЭТОГО фейка перед прокачкой. Порядок
// запросов детерминирован: каждый тест доводит свои запросы до конца
// (очередь и _closedWaiting пусты на границах тестов), поэтому ответы
// не перемешиваются: T-CLEAN — 1 запрос/1 ответ; T-SELECT — 1+1
// (первичная загрузка + переоткрытие); T-REFRESH — 1 (загрузка) + 1
// (кнопка «Загрузить модели», 403). Утверждения не ослаблены: проверка
// нового сетевого запроса в T-REFRESH считает requestCount на общем
// клиенте ПОСЛЕ первичной загрузки этого теста. Хелпер _installOverrides
// удалён — после правки он неиспользуем (unused_element = fatal в CI).
// Продакшен-файлы не менялись: дифф 1c580b8 (детальный текст ошибки в
// catch + сохранение выбора в подключение) к первой прокачке панели не
// относится и теперь впервые реально проверяется живым тестом.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/storage.dart';
import '../lib/widgets/connection_models_panel.dart';

// ---------- фейковый HTTP-слой (паттерн a6_oauth_live_refresh_test) ----------

class _QueuedResponse {
  final int status;
  final String body;
  _QueuedResponse(this.status, this.body);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, String> _values = <String, String>{};

  @override
  String? value(String name) => _values[name];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name] = '$value';
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name] = '$value';
  }

  @override
  void remove(String name, Object value) {
    _values.remove(name);
  }

  @override
  void removeAll(String name) {
    _values.remove(name);
  }

  @override
  void clear() {
    _values.clear();
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach((name, value) => action(name, <String>[value]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  final int statusCode;
  final String body;
  final HttpHeaders headers;

  _FakeResponse(this.statusCode, this.body) : headers = _FakeHttpHeaders();

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => true;

  @override
  int get contentLength => utf8.encode(body).length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  // package:http (IOClient.send) безусловно читает redirects и cookies:
  // типизированные пустые списки вместо noSuchMethod (см. a6-тест).
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  List<Cookie> get cookies => const <Cookie>[];

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final controller = StreamController<List<int>>();
    controller.add(utf8.encode(body));
    controller.close();
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError ?? false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRequest implements HttpClientRequest {
  _FakeRequest(this._client, this._uri);

  final _FakeHttpClient _client;
  final Uri _uri;
  final Completer<HttpClientResponse> _done =
      Completer<HttpClientResponse>();
  bool _responded = false;

  final HttpHeaders _headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;
  @override
  int contentLength = 0;
  @override
  bool bufferOutput = true;

  @override
  Uri get uri => _uri;

  @override
  String get method => 'GET';

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() {
    _client._onClosed(this);
    return _done.future;
  }

  @override
  Future<HttpClientResponse> get done => _done.future;

  void completeWith(int status, String body) {
    if (_responded) return;
    _responded = true;
    _done.complete(_FakeResponse(status, body));
  }

  @override
  void add(List<int> data) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {}

  @override
  void write(Object? object) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpClient implements HttpClient {
  final List<_FakeRequest> requests = <_FakeRequest>[];
  final List<_QueuedResponse> _queued = <_QueuedResponse>[];
  final List<_FakeRequest> _closedWaiting = <_FakeRequest>[];

  /// Число начатых сетевых запросов (каждый openUrl = один запрос).
  int requestCount = 0;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    requestCount++;
    final req = _FakeRequest(this, url);
    requests.add(req);
    return req;
  }

  void _onClosed(_FakeRequest req) {
    if (_queued.isNotEmpty) {
      final r = _queued.removeAt(0);
      req.completeWith(r.status, r.body);
    } else {
      _closedWaiting.add(req);
    }
  }

  /// Тест кладёт следующий ответ: он уходит в первый закрытый, но ещё не
  /// отвеченный запрос, либо встаёт в очередь до его закрытия.
  void enqueueResponse(String body, {int status = 200}) {
    final q = _QueuedResponse(status, body);
    if (_closedWaiting.isNotEmpty) {
      final req = _closedWaiting.removeAt(0);
      req.completeWith(q.status, q.body);
    } else {
      _queued.add(q);
    }
  }

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  String? userAgent;

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHttpOverrides extends HttpOverrides {
  final _FakeHttpClient client = _FakeHttpClient();

  @override
  HttpClient createHttpClient(SecurityContext? context) => client;
}

// ---------- помощники ----------

String _modelsBody(List<String> ids) => jsonEncode(<String, dynamic>{
      'data': <Map<String, dynamic>>[
        for (final id in ids)
          <String, dynamic>{'id': id, 'name': id},
      ],
    });

/// Изолированное состояние теста: чистое хранилище и подключение,
/// совпадающее с реквизитами панели (effectiveConfig отдаёт ту же пару
/// адрес/ключ — выбор модели разрешён без ошибок «чужой профиль»).
Future<void> _resetState() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  await storage.init();
  await settings.load();
  await presets.load();
  settings.apiKey = 'sk-l10-panel-key';
  settings.baseUrl = 'https://catalog.example.com/api/v1';
}

Future<void> _pumpPanel(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: ConnectionModelsPanel(
          connectionId: 'polza-l10',
          baseUrl: 'https://catalog.example.com/api/v1',
          apiKey: 'sk-l10-panel-key',
        ),
      ),
    ),
  ));
  await tester.pump();
}

/// Прокачка пути «запрос → ответ → разбор → setState» ограниченным
/// циклом runAsync/pump (см. a6_oauth_live_refresh_test.dart): пока
/// загрузка идёт, спиннер планирует кадры бесконечно, и pumpAndSettle
/// небезопасен.
Future<void> _pumpUntilModels(WidgetTester tester) async {
  var shown = false;
  for (var i = 0; i < 60 && !shown; i++) {
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 100));
    shown = find.byType(DropdownButtonFormField<String>).evaluate().isNotEmpty;
  }
  expect(shown, isTrue, reason: 'список моделей не появился за 60 шагов');
}

Future<void> _disposePanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

// ---------- тесты ----------

void main() {
  // L10-model-panel-cleanup-fix-heal1: один фейковый HttpClient на весь
  // файл вместо подмены HttpOverrides.global в каждом тесте. Глобальный
  // сервис каталога (providerCatalog), которым пользуется панель, создаёт
  // свой HTTP-клиент лениво — при первом sync, в зоне первого теста, — и
  // дальше ходит ИМЕННО в него. Один общий фейк получает все запросы всех
  // тестов; каждый тест кладёт свой ответ в очередь ПЕРЕД прокачкой
  // панели (см. подробности в шапке файла).
  late _FakeHttpOverrides overrides;

  setUpAll(() {
    overrides = _FakeHttpOverrides();
    HttpOverrides.global = overrides;
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets(
      'L10-PANEL-T-CLEAN: в панели нет «обновлено», видимого '
      '«Выберите модель» и «Подключение:»; dropdown доступен '
      'и имеет семантическое имя', (tester) async {
    await _resetState();
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['m-a', 'm-b']));

    await _pumpPanel(tester);
    await _pumpUntilModels(tester);

    expect(find.textContaining('обновлено'), findsNothing,
        reason: 'строка «Моделей: N · обновлено ЧЧ:ММ:СС» удалена');
    expect(find.text('Выберите модель'), findsNothing,
        reason: 'видимая подпись dropdown удалена');
    expect(find.textContaining('Подключение:'), findsNothing,
        reason: 'строка «Подключение: адрес» удалена');

    // Dropdown доступен: поле в дереве и носит семантическое имя
    // (модель ещё не выбрана — объявляется «Выберите модель»).
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(
      find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Выберите модель'),
      findsOneWidget,
      reason: 'когда модель не выбрана, dropdown имеет семантическое имя',
    );

    await _disposePanel(tester);
  });

  testWidgets(
      'L10-PANEL-T-SELECT: выбор второй модели сохраняется в '
      'подключение и остаётся выбранным после переоткрытия панели',
      (tester) async {
    await _resetState();
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['m-a', 'm-b']));

    await _pumpPanel(tester);
    await _pumpUntilModels(tester);

    // Выбираем вторую модель из списка.
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('m-b').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(presets.active?.model, 'm-b',
        reason: 'модель сохранена в активный пресет');
    expect(effectiveConfig().model, 'm-b',
        reason: 'модель стала активной для запросов');
    // Сообщение об ошибке выбора НЕ показано.
    expect(find.textContaining('Не удалось сохранить'), findsNothing);

    await _disposePanel(tester);

    // Переоткрытие панели: свежая загрузка каталога, прежний выбор.
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['m-a', 'm-b']));
    await _pumpPanel(tester);
    await _pumpUntilModels(tester);

    final field = tester.widget<DropdownButtonFormField<String>>(
      find.byType(DropdownButtonFormField<String>),
    );
    expect(field.initialValue, 'm-b',
        reason: 'после переоткрытия панели модель остаётся выбранной');
    await _disposePanel(tester);
  });

  testWidgets(
      'L10-PANEL-T-REFRESH: нажатие «Загрузить модели» выполняет '
      'новый сетевой запрос, ошибка остаётся видимой, список не '
      'исчезает', (tester) async {
    await _resetState();
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['m-a', 'm-b']));

    await _pumpPanel(tester);
    await _pumpUntilModels(tester);
    final before = overrides.client.requestCount;
    expect(before, greaterThanOrEqualTo(1),
        reason: 'первичная загрузка каталога выполнила сетевой запрос');

    // Обновление с ошибкой сервера: сообщение видно, кнопка работает.
    overrides.client.enqueueResponse(
      jsonEncode(<String, dynamic>{'error': 'forbidden'}),
      status: 403,
    );
    await tester.tap(
        find.widgetWithText(OutlinedButton, 'Загрузить модели'));
    var errorShown = false;
    for (var i = 0; i < 60 && !errorShown; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
      errorShown = find.textContaining('Ошибка 403').evaluate().isNotEmpty;
    }
    expect(errorShown, isTrue,
        reason: 'ошибка загрузки остаётся видимой пользователю');
    expect(overrides.client.requestCount, greaterThan(before),
        reason:
            'нажатие кнопки выполнило реальный сетевой запрос — удаление '
            'подписи «обновлено» не отключило кнопку/таймер обновления');
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget,
        reason: 'прежний список моделей не исчез при ошибке');
    await _disposePanel(tester);
  });
}
