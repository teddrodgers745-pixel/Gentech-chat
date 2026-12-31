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
// L10-model-panel-cleanup-fix3 (CI run 49183391181, шаг Run tests:
// диагностика reason подтвердила — в обоих падениях fakeHttp
// requestCount=1 по файлу (единственный запрос сделал T-CLEAN),
// queuedAnswers=60, waitingRequests=0): запрос панели ВООБЩЕ НЕ ДОХОДИТ
// ДО HTTP. Между открытием панели и сетью в ProviderCatalogService.sync()
// два ожидания: await loadCache() и дедупликация _syncingById.
// Дедупликация исключена (уникальные cid, fix2). Остаётся loadCache():
// _loadFuture ??= _readCache() — future создаётся ОДИН раз на процесс,
// в FakeAsync-зоне первого testWidgets (внутри — реальный IO через
// path_provider). Тесты 2/3 ожидают тот же future синглтона
// providerCatalog, созданный в чужой зоне, — ожидание не завершается,
// sync не доходит до _download. В реальном приложении дефекта нет
// (одна зона, настоящее время) — это дефект тестовой изоляции.
//
// Фикс fix3: ProviderCatalogService.debugResetForTest() — сброс ВСЕГО
// межтестового состояния синглтона (_loadFuture = null — ключевой пункт:
// следующий loadCache() стартует заново в зоне текущего теста; плюс
// очистка _syncingById/_syncingIdentityById/_syncingForceById/_downloads
// и кэша в памяти _byConnection/_syncedAt/_fingerprintById/
// _lastConnectionById). Вызов — в _resetState КАЖДОГО теста, до
// pumpWidget. Продакшн-поведение сервиса не изменено.
//
// Правки fix2 СОХРАНЕНЫ (не откатывать): уникальные connectionId и
// apiKey на тест, кормление ответами в цикле прокачки, идемпотентный
// close() фейка, слив leftovers, диагностика в reason падения.
//
// L10-model-panel-cleanup-fix4 (CI run 49190166106, шаг Run tests:
// T-CLEAN и T-SELECT зелёные — сброс синглтона работает; T-REFRESH
// падает на tap(): finder нашёл 0 виджетов с type OutlinedButton,
// являющихся предками текста «Загрузить модели»). Причина: кнопка в
// панели — OutlinedButton.icon (lib/widgets/connection_models_panel.dart),
// который создаёт экземпляр ПОДКЛАССА _OutlinedButtonWithIcon.
// find.widgetWithText(OutlinedButton, ...) в конечном счёте опирается на
// find.byType — ТОЧНОЕ сравнение runtimeType, подкласс не совпадает.
// Это дефект finder-а в тесте, а не панели. Продакшн-кнопка не менялась.
// Фикс fix4: нажатие — по тексту метки кнопки find.text('Загрузить
// модели') (единственный в панели, первый виджет колонки — на экране;
// ensureVisible на случай прокрутки). Жест по метке доходит до
// InkWell кнопки, onPressed срабатывает как раньше. Остальной сценарий
// T-REFRESH сохранён: clearResponses + один 403 перед нажатием, цикл
// ожидания «Ошибка 403» без подкармливания 200, утверждения не
// ослаблены: ошибка видна, requestCount вырос, dropdown не исчез.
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
import '../lib/core/catalog/provider_catalog_service.dart';
import '../lib/core/security/secure_secret_store.dart';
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
///
/// L10-fix3: сброс синглтона providerCatalog КАЖДОГО теста, до
/// pumpWidget. Ключевой пункт — _loadFuture = null: future чтения кэша
/// создаётся заново в FakeAsync-зоне ТЕКУЩЕГО теста; future из зоны
/// чужого теста не завершается никогда, и sync() навсегда висит на
/// `await loadCache()`, не доходя до _download.
/// Heal L49: settings.load() читает секреты из Keystore-канала;
/// без мока канал в FakeAsync-зоне testWidgets не отвечает и
/// _resetState висел до 10-минутного таймаута (все 3 теста CI
/// #1056). Секреты — в памяти процесса теста.
class _MemorySecretBackend implements SecretBackend {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<bool> write(String name, String value) async {
    values[name] = value;
    return true;
  }

  @override
  Future<bool> delete(String name) async {
    values.remove(name);
    return true;
  }
}

Future<void> _resetState(String apiKey) async {
  secureSecrets.debugSetBackend(_MemorySecretBackend());
  secureSecrets.debugClearMemory();
  providerCatalog.debugResetForTest();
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
    shown = find.byKey(const ValueKey<String>('connection_model_pick')).evaluate().isNotEmpty;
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
  // изоляция обеспечивается НЕ пересозданием фейка, а сбросом синглтона
  // каталога (fix3), уникальными connectionId/apiKey каждого теста
  // (реестры и кэш синглтона), цикловым подкармливанием ответов,
  // идемпотентным close() и сливом leftovers.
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
    // L68: пустой dropdown убран — компактная строка выбора.
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);
    expect(find.byKey(const ValueKey<String>('connection_model_pick')),
        findsOneWidget);
    expect(find.text('Не выбрана'), findsOneWidget);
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
    await tester.tap(find.byKey(const ValueKey<String>('connection_model_pick')));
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

    expect(find.text('M B'), findsOneWidget,
        reason: 'после переоткрытия панели модель остаётся выбранной '
            'и показана человеческим именем');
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
    // L10-fix4: OutlinedButton.icon создаёт ПОДКЛАСС _OutlinedButtonWithIcon,
    // а find.widgetWithText(OutlinedButton, ...) сравнивает runtimeType
    // ТОЧНО (find.byType) — подкласс не совпадал и finder был пуст.
    // Нажимаем по тексту метки кнопки: она единственная в панели, жест
    // доходит до её InkWell. Метка — первый виджет колонки панели, но
    // на случай прокрутки сначала ensureVisible.
    final refreshLabel = find.text('Загрузить модели и цены');
    expect(refreshLabel, findsOneWidget,
        reason: 'метка кнопки «Загрузить модели» присутствует в панели');
    await tester.ensureVisible(refreshLabel);
    await tester.pump();
    await tester.tap(refreshLabel);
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
    expect(find.byKey(const ValueKey<String>('connection_model_pick')),
        findsOneWidget,
        reason: 'прежний список моделей не исчез при ошибке');
    await _disposePanel(tester);
  });
}
