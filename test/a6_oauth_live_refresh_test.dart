// A6-oauth-live-refresh: живые тесты дедупликации force: true в
// ProviderCatalogService и живого статуса панели моделей.
//
// A6-T-FORCE-REFETCH: sync(force: true), пришедший на уже запущенный
// sync(force: false), не возвращает кэшированный результат, а выполняет
// реальный сетевой запрос (_download) и обновляет lastSyncedAt.
// A6-T-REFRESH-UI: ConnectionModelsPanel показывает спиннер во время
// загрузки и выпадающий список моделей после успешного sync(force: true).
// L10-model-panel-cleanup: строка статуса «Моделей: N · обновлено
// ЧЧ:ММ:СС» удалена по требованию пользователя — теперь UI-тест
// проверяет отсутствие этой строки и наличие dropdown с семантической
// меткой.
//
// Тесты не полагаются на сеть: HttpClient подменяется через
// HttpOverrides.global (как в f5_image_reload_test), ответы кладёт
// сам тест. Переопределение восстанавливается в tearDown.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/catalog/provider_catalog_service.dart';
import '../lib/widgets/connection_models_panel.dart';

// ---------- фейковый HTTP-слой ----------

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

  // A6-fix2-runtests: package:http (IOClient.send) БЕЗУСЛОВНО читает
  // `response.redirects`, пересчитывая итоговый URL по цепочке редиректов,
  // и обращается к типизированным полям ответа напрямую, минуя
  // noSuchMethod-фолбэк: null из noSuchMethod ронял разбор ответа
  // TypeError'ом («type 'Null' is not a subtype of type
  // 'List<RedirectInfo>'»), из-за чего КАЖДЫЙ ответ фейка ловился
  // в ProviderCatalogService._download как «сетевая ошибка». Явно
  // возвращаем пустые списки: редиректов и cookies у фейка нет.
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

Future<void> _waitFor(bool Function() condition, {String? message}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail(message ?? 'Условие не выполнилось за 10 секунд');
}

void _installOverrides(_FakeHttpOverrides overrides) {
  // Dart 3.9: у HttpOverrides остался только сеттер global — геттер
  // удалён из SDK, прежний паттерн «прочитать прежнее значение и вернуть
  // его в tearDown» больше не компилируется. Каждый тест этого файла
  // ставит свои overrides, tearDown обнуляет их.
  HttpOverrides.global = overrides;
  addTearDown(() {
    HttpOverrides.global = null;
  });
}

// ---------- тесты ----------

void main() {
  test(
      'A6-T-FORCE-REFETCH: force: true на запущенном force: false выполняет '
      'новый сетевой запрос и обновляет lastSyncedAt', () async {
    final overrides = _FakeHttpOverrides();
    _installOverrides(overrides);

    final svc = ProviderCatalogService();
    expect(svc.lastSyncedAt('polza-a6'), isNull);

    const conn = CatalogConnection(
      id: 'polza-a6',
      baseUrl: 'https://catalog.example.com/api/v1',
      apiKey: 'sk-a6',
    );

    // 1) sync(force: false) запущен и ДЕРЖИТСЯ: ответ сервера ещё не отдан.
    final first = svc.sync(conn, force: false);
    await _waitFor(
      () => overrides.client.requestCount >= 1,
      message: 'force:false не начал сетевой запрос',
    );

    // 2) параллельный force: true — НЕ должен вернуть кэш от force:false.
    final forced = svc.sync(conn, force: true);

    // 3) отдаём первый ответ — завершает force:false (одна модель).
    overrides.client.enqueueResponse(_modelsBody(const <String>['model-a']));
    final r1 = await first;
    expect(r1.error, isNull);
    expect(r1.entries.map((e) => e.id), contains('model-a'));

    final at1 = svc.lastSyncedAt('polza-a6');
    expect(at1, isNotNull);

    // 4) force:true обязан начать СВОЙ сетевой запрос: до фикса он
    //    возвращал кэшированный результат и requestCount оставался 1.
    await _waitFor(
      () => overrides.client.requestCount >= 2,
      message:
          'force:true не выполнил реальный сетевой запрос — дедупликация '
          'по-прежнему подавляет force кэшем от force:false',
    );

    // 5) второй ответ содержит дополнительную модель — доказательство
    //    свежего сетевого запроса, а не кэша.
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['model-a', 'model-b']));
    final r2 = await forced;
    expect(r2.error, isNull);
    expect(r2.entries.map((e) => e.id), contains('model-b'));
    expect(svc.entryCountOf('polza-a6'), 2);

    // lastSyncedAt сдвинулся после force-обновления.
    final at2 = svc.lastSyncedAt('polza-a6');
    expect(at2, isNotNull);
    expect(at2!.isAfter(at1!), isTrue);
  });

  test(
      'A6-T-FORCE-TTL: свежий кэш + force: false не делает сетевой запрос, '
      'lastSyncedAt для неизвестного подключения — null', () async {
    final overrides = _FakeHttpOverrides();
    _installOverrides(overrides);

    final svc = ProviderCatalogService();
    const conn = CatalogConnection(
      id: 'polza-ttl',
      baseUrl: 'https://catalog.example.com/api/v1',
      apiKey: 'sk-ttl',
    );

    // A6-fix2-runtests: ответ сервера кладём ДО вызова sync. Раньше
    // enqueue отсутствовал вовсе: запрос закрывался и вечно ждал ответа
    // в _closedWaiting, тест подвисал до 30-секундного сервис-таймаута
    // и падал с «Сервер не ответил за 30 секунд.» на expect(r1.error).
    overrides.client.enqueueResponse(_modelsBody(const <String>['model-ttl']));

    final r1 = await svc.sync(conn, force: false);
    expect(r1.error, isNull);
    expect(overrides.client.requestCount, 1);
    expect(svc.lastSyncedAt('polza-ttl'), isNotNull);

    // Свежий кэш: TTL не истёк — второй force:false идёт из кэша.
    final r2 = await svc.sync(conn, force: false);
    expect(r2.error, isNull);
    expect(r2.entries, isNotEmpty);
    expect(overrides.client.requestCount, 1);

    expect(svc.lastSyncedAt('нет-такого-подключения'), isNull);
  });

  testWidgets(
      'A6-T-REFRESH-UI: спиннер во время загрузки и dropdown '
      'моделей после успешного обновления (L10: строка «обновлено» '
      'удалена)', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final overrides = _FakeHttpOverrides();
    _installOverrides(overrides);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: ConnectionModelsPanel(
            connectionId: 'polza-ui-a6',
            baseUrl: 'https://catalog.example.com/api/v1',
            apiKey: 'sk-ui-a6',
          ),
        ),
      ),
    ));
    await tester.pump();

    // Во время загрузки виден спиннер вместо значка кнопки.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // Отдаём ответ каталога: две модели.
    overrides.client
        .enqueueResponse(_modelsBody(const <String>['ui-model-1', 'ui-model-2']));

    // A6-fix2-runtests: прокачиваем путь «запрос → ответ → разбор →
    // setState» явным ОГРАНИЧЕННЫМ циклом вместо pumpAndSettle. Пока
    // загрузка идёт, спиннер планирует кадры бесконечно, и «голый»
    // pumpAndSettle упирается в собственный таймаут, а не в честный
    // результат. Чередование runAsync (двигает реальный event loop —
    // в нём движок доставляет ответы платформенных каналов path_provider,
    // на которыхFakeAsync-цепочка кэша каталога может подвисать) и
    // pump с длительностью (двигает FakeAsync: таймеры и микротаски
    // цепочки ответа) гарантированно прокачивает и тот, и другой.
    // 60 шагов по 100 мс — запас больше, чем нужно, но меньше
    // 30-секундного сервис-таймаута _download.
    var dropdownShown = false;
    for (var i = 0; i < 60 && !dropdownShown; i++) {
      await tester.runAsync(() =>
          Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 100));
      dropdownShown =
          find.byKey(const ValueKey<String>('connection_model_pick')).evaluate().isNotEmpty;
    }
    expect(
      dropdownShown,
      isTrue,
      reason:
          'выпадающий список моделей не появился: загрузка не завершилась '
          'за 60 шагов прокачки',
    );

    expect(find.byType(CircularProgressIndicator), findsNothing);

    // L10-model-panel-cleanup: строка «Моделей: N · обновлено ЧЧ:ММ:СС»
    // удалена; видимая подпись «Выберите модель» убрана, семантическое
    // имя dropdown сохранено.
    expect(find.textContaining('обновлено'), findsNothing);
    expect(find.text('Выберите модель'), findsNothing);
    expect(
      find.byWidgetPredicate((w) =>
          w is Semantics && w.properties.label == 'Выберите модель'),
      findsOneWidget,
    );

    // Размонтирование панели, чтобы периодический таймер автобновления
    // был отменён и тест не оставил pending-таймеров. Прокачиваем
    // финальный кадр обычным pump: pumpAndSettle здесь избыточен и
    // небезопасен при остаточных анимациях.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
