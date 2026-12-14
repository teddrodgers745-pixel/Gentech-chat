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
// L10-model-panel-cleanup-fix2 (CI run 49157140074, шаг Run tests:
// L10-PANEL-T-SELECT и L10-PANEL-T-REFRESH падают в _pumpUntilModels —
// «список моделей не появился за 60 шагов» — на ПЕРВОЙ загрузке панели;
// T-CLEAN зелёный; «[caps] polza-l10: моделей 2» в логе ровно один раз,
// т.е. sync завершился только в первом тесте, а во 2-м/3-м запрос
// повисает: ни caps, ни ошибки).
//
// Причина — межтестовое связывание процесс-глобальных состояний:
//  * панель ходит в глобальный синглтон providerCatalog; все три теста
//    использовали ОДИН connectionId 'polza-l10' и ОДНУ пару адрес/ключ,
//    а значит ОДНУ identity в _downloads, ОДИН слот в _syncingById и
//    общие отпечатки/файлы кэша сервиса (provider_catalog_service.dart);
//  * HTTP-слой фейковый и тоже процесс-глобальный (один
//    _FakeHttpOverrides/_FakeHttpClient на файл): его очереди
//    _queued/_closedWaiting живут между тестами, а enqueueResponse
//    раздаёт ответы FIFO — сначала висящим запросам из _closedWaiting;
//  * close() у _FakeRequest не был идемпотентным: _onClosed вызывался
//    при каждом close(), поэтому одно физическое обращение могло
//    попасть в _closedWaiting дважды (package:http при отправке тела
//    финализирует поток, закрывая запрос, и затем ждёт close()).
// Итог: T-CLEAN оставляет после себя недоеденный «зомби»-запрос (и/или
// future-остатки реестров синглтона, рождённые в FakeAsync-зоне первого
// теста); в T-SELECT/T-REFRESH единственный положенный ответ съедается
// зомби, запрос панели паркуется в _closedWaiting при пустой очереди,
// _download (client.get().timeout(30с) — фейковые 30с в FakeAsync не
// наступают) не завершается, sync не возвращается: модели не появляются.
// Общий предшествующий симптом и у пер-тестовых overrides (до heal1),
// и у одного общего фейка (heal1): каждая из тех правок снимала лишь
// одно ребро связности, путь голодания ответа оставался.
//
// Фикс (три изолирующих слоя + диагностика):
// 1. Уникальный connectionId и apiKey на каждый тест и уникальный
//    connectionId на переоткрытие панели в T-SELECT (паттерн a6-теста):
//    дедупликация (_syncingById по cid, _downloads по identity) и кэш
//    синглтона (отпечатки, файлы) перестают связывать тесты. Ключ меняется
//    вместе с cid, чтобы identity тоже была уникальной; в T-SELECT ключ
//    один на оба открытия (иначе effectiveConfig() не совпадёт с реквизитами
//    панели и выбор модели не проверится), а cid разный.
// 2. _pumpUntilModels КОРМИТ фейк ответами в цикле прокачки
//    (enqueueResponse перед каждой итерацией): если ответ съел чужой
//    ожидающий запрос, следующий ответ дойдёт до запроса панели. Лишние
//    ответы безвредны; leftovers сливаются clearResponses() (в tearDown и
//    явно в T-REFRESH перед 403 — иначе кнопочный запрос получил бы остаток
//    200 вместо 403). Цикл ожидания ошибки 403 НЕ подкармливает клиента.
// 3. close() у _FakeRequest сделан идемпотентным — зомби-запросы в
//    _closedWaiting больше не рождаются от двойного close.
// 4. reason падения _pumpUntilModels (и ожидания ошибки 403) содержит
//    диагностику фейка: requestCount, число очередных ответов и число
//    ожидающих запросов — следующее падение само назовёт причину
//    (requestCount=0 — запрос не ушёл, зависание выше по цепочке sync;
//    waitingRequests>0 — ответы съедаются чужими запросами).
//
// Утверждения не ослаблены; три удалённые строки панели не возвращены;
// продакшн-правки 1c580b8 и L10-heal1 по виджету не трогались.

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
  bool _closeStarted = false;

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

  // L10-fix2: close() идемпотентен. package:http может закрыть запрос
  // дважды (поток тела финализируется с закрытием и затем ждётся
  // явный close()); без флага второй close() заново регистрировал бы
  // запрос в _closedWaiting фейка — «зомби», съедающий ответы later
  // тестов (enqueueResponse раздаёт FIFO сначала висящим запросам).
  @override
  Future<HttpClientResponse> close() {
    if (!_closeStarted) {
      _closeStarted = true;
      _client._onClosed(this);
    }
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

  /// Число ответов, ещё не отданных никакому запросу (в очереди).
  int get queuedCount => _queued.length;

  /// Число закрытых запросов, ожидающих ответа. >0 на границе теста
  /// означает, что ответы съедаются чужими незавершёнными запросами.
  int get waitingCount => _closedWaiting.length;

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

  /// L10-fix2: слив leftovers. Цикл прокачки подкладывает ответов больше,
  /// чем нужно (лишние безвредны), но перед ответом с другим статусом
  /// (403 в T-REFRESH) очередь обязательно чистится — иначе запрос от
  /// кнопки «Загрузить модели» получил бы остаток 200 со списком.
  void clearResponses() {
    _queued.clear();
    _closedWaiting.clear();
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
///
/// L10-fix2: apiKey уникален на тест (identity каталога, отпечаток и
/// файлы кэша синглтона больше не связывают тесты; базовый адрес общий).
Future<void> _resetState(String apiKey) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  await storage.init();
  await settings.load();
  await presets.load();
  settings.apiKey = apiKey;
  settings.baseUrl = 'https://catalog.example.com/api/v1';
}

Future<void> _pumpPanel(
  WidgetTester tester, {
  required String connectionId,
  required String apiKey,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: ConnectionModelsPanel(
          connectionId: connectionId,
          baseUrl: 'https://catalog.example.com/api/v1',
          apiKey: apiKey,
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
///
/// L10-fix2: цикл КОРМИТ фейковый клиент ответом перед каждой итерацией.
/// Не полагаемся на один ответ, положенный до pumpWidget: если ответ был
/// съеден чужим ожидающим запросом (или запрос панели успел закрыться в
/// пустую очередь), следующий ответ дойдёт до запроса панели. Лишние
/// ответы в очереди безвредны и сливаются clearResponses().
Future<void> _pumpUntilModels(
  WidgetTester tester,
  _FakeHttpClient client,
  String modelsBody,
) async {
  var shown = false;
  for (var i = 0; i < 60 && !shown; i++) {
    client.enqueueResponse(modelsBody);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 100));
    shown = find.byType(DropdownButtonFormField<String>).evaluate().isNotEmpty;
  }
  expect(shown, isTrue,
      reason: 'список моделей не появился за 60 шагов; fakeHttp: '
          'requestCount=${client.requestCount}, '
          'queuedAnswers=${client.queuedCount}, '
          'waitingRequests=${client.waitingCount}. '
          'requestCount=0 — запрос панели не ушёл (зависание выше по '
          'цепочке sync: кэш/реестры синглтона); waitingRequests>0 — '
          'ответы съедаются чужими незавершёнными запросами в '
          '_closedWaiting и запрос панели голодает');
}

Future<void> _disposePanel(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

// ---------- тесты ----------

void main() {
  // Один фейковый HttpClient на весь файл (heal1): запросы сервиса
  // создают http.Client() лениво и все попадают в этот фейк. Межтестовая
  // изоляция обеспечивается НЕ пересозданием фейка, а уникальными
  // connectionId/apiKey каждого теста (реестры и кэш синглтона), цикловым
  // подкармливанием ответов, идемпотентным close() и сливом leftovers.
  late _FakeHttpOverrides overrides;

  setUpAll(() {
    overrides = _FakeHttpOverrides();
    HttpOverrides.global = overrides;
  });

  tearDown(() {
    // Гигиена: никакие leftovers/зомби не перетекают в следующий тест.
    overrides.client.clearResponses();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets(
      'L10-PANEL-T-CLEAN: в панели нет «обновлено», видимого '
      '«Выберите модель» и «Подключение:»; dropdown доступен '
      'и имеет семантическое имя', (tester) async {
    const cid = 'polza-l10-clean';
    const key = 'sk-l10-panel-clean';
    await _resetState(key);

    await _pumpPanel(tester, connectionId: cid, apiKey: key);
    await _pumpUntilModels(tester, overrides.client,
        _modelsBody(const <String>['m-a', 'm-b']));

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
      'подключение и остаётся выбранным после переоткрытия панели', (tester) async {
    // Уникальный cid на каждое открытие панели (паттерн a6): слот
    // дедупликации _syncingById и запись кэша/lastConnection синглтона
    // не связывают первое и второе открытия.
    const cidFirst = 'polza-l10-sel-open1';
    const cidReopen = 'polza-l10-sel-open2';
    const key = 'sk-l10-panel-sel';
    await _resetState(key);

    await _pumpPanel(tester, connectionId: cidFirst, apiKey: key);
    await _pumpUntilModels(tester, overrides.client,
        _modelsBody(const <String>['m-a', 'm-b']));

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

    // Переоткрытие панели: свежая загрузка каталога (свой cid), прежний
    // выбор. Ключ/адрес те же — effectiveConfig() совпадает с реквизитами
    // панели, выбор модели разрешён и виден в initialValue.
    await _pumpPanel(tester, connectionId: cidReopen, apiKey: key);
    await _pumpUntilModels(tester, overrides.client,
        _modelsBody(const <String>['m-a', 'm-b']));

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
    const cid = 'polza-l10-refresh';
    const key = 'sk-l10-panel-refresh';
    await _resetState(key);

    await _pumpPanel(tester, connectionId: cid, apiKey: key);
    // Первичная загрузка: цикл подкладывает только 200 со списком.
    await _pumpUntilModels(tester, overrides.client,
        _modelsBody(const <String>['m-a', 'm-b']));
    final before = overrides.client.requestCount;
    expect(before, greaterThanOrEqualTo(1),
        reason: 'первичная загрузка каталога выполнила сетевой запрос');

    // Обновление с ошибкой сервера: сообщение видно, кнопка работает.
    // Лишние 200 от цикла прокачки сливаем ДО 403 — иначе запрос от
    // кнопки получит остаток 200 со списком вместо ошибки. После этого
    // цикл ожидания ошибки клиента НЕ подкармливает.
    overrides.client.clearResponses();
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
        reason: 'ошибка загрузки остаётся видимой пользователю; fakeHttp: '
            'requestCount=${overrides.client.requestCount}, '
            'queuedAnswers=${overrides.client.queuedCount}, '
            'waitingRequests=${overrides.client.waitingCount}');
    expect(overrides.client.requestCount, greaterThan(before),
        reason:
            'нажатие кнопки выполнило реальный сетевой запрос — удаление '
            'подписи «обновлено» не отключило кнопку/таймер обновления');
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget,
        reason: 'прежний список моделей не исчез при ошибке');
    await _disposePanel(tester);
  });
}
