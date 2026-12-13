// Тесты R-MEDIA-1-three-routes: три медиа-пути RouterAI.
//
// Проверяется полный путь исполнителей против перехваченного HTTP
// (HttpOverrides: и package:http, и Dio выполняются через dart:io HttpClient):
//  1) R-MEDIA-1-T-IMAGE — синхронный POST /api/v1/images с плоским телом
//     и input_references; data[0].b64_json материализуется в файл,
//     usage.cost доходит до GenCompleted;
//  2) R-MEDIA-1-T-CHAT-IMAGE — диалоговая image-модель в /chat/completions:
//     тело несет modalities ["image","text"], картинки из message.images
//     и delta.images отображаются в чате даже при content: null;
//  3) R-MEDIA-1-T-VIDEO — асинхронный POST /api/v1/videos с плоским телом
//     (duration — int), опрос GET /api/v1/videos/{id} (или polling_url),
//     скачивание готового ролика через /content с Authorization.
//
// Идентификаторы моделей — из ЖИВОГО каталога RouterAI
// (GET /api/v1/models; сверено с
// routerai.ru/docs/guides/overview/multimodal/video-generation):
//  - recraft/recraft-v4-pro — image-модель (output_modalities: ["image"],
//    supported_parameters: aspect_ratio/n/input_references);
//  - bytedance/seedance-2.0 — видео-модель ("video" в output_modalities);
//  - google/gemini-2.5-flash-image — диалоговая image-модель
//    (mediaParams['chat_image_output'], R-CAT-1).
//
// R-MEDIA-1-three-routes-heal1 (лог CI run 47561810596, шаг 9 Analyze
// Code, ошибки только в ЭТОМ файле, тесты не исполнялись):
//  1) invalid_override: '_StubHttpHeaders.remove' не соответствует
//     сигнатуре dart:io HttpHeaders.remove('String name, Object value') —
//     у HttpHeaders.remove НЕТ именованного preserveHeaderCase (он есть
//     только у add/set). Сигнатура приведена к интерфейсу.
//  2) override_on_non_overriding_member: у dart:io HttpHeaders нет
//     геттера 'map' — геттер удален вместе с @override (нигде не читался).
//
// R-MEDIA-1-three-routes-heal2 (лог CI run 47562034641, шаг 10 Run tests,
// единственное падение R-MEDIA-1-T-CHAT-IMAGE на 430:5 — «Expected:
// contains '![изображение](' / Actual: ''» — нестримовый text1 прошел,
// упал потоковый text2). Причина — в САМОЙ фикстуре SSE, не в приложении:
// первая дельта была разрезана \n ВНУТРИ JSON ('"content":null,\n
// "images":...'). LineSplitter делит SSE-поток построчно: первая строка —
// оборванный JSON (FormatException, проглатывается штатным catch (_) в
// _roundOnce), вторая — без префикса 'data:' (не парсится вовсе), поэтому
// delta.images никогда не разбирался и итоговый контент оставался пустым.
// Реальные провайдеры (в том числе OpenRouter-совместимый RouterAI) отдают
// каждый событийный JSON ОДНОЙ строкой data: — фикстура приведена к этому
// формату. Поведение приложения не менялось.
//
// R-MEDIA-1-fix-runtests (лог CI run 47562404137, шаг 10 Run tests,
// единственное падение — снова R-MEDIA-1-T-CHAT-IMAGE, но УЖЕ на 448:5 —
// потоковая часть text2, «Expected: contains '![изображение](' /
// Actual: ''»). Причина — в САМОЙ фикстуре SSE, не в приложении:
// в первой дельте не хватало ЗАКРЫВАЮЩЕЙ СКОБКИ корневого JSON-объекта
// (после url шли '}}]}}]' — image_url, элемент images, массив images,
// delta, choice, choices — а корневой '{' оставался открытым).
// jsonDecode бросал FormatException, штатно глотавшийся catch (_) в
// _roundOnce, строка дельты пропускалась целиком: delta.images не
// разбирался, контент оставался пустым — тот же симптом, что и в heal2,
// но с другой причиной. Реальные провайдеры отдают ВАЛИДНЫЙ JSON одной
// строкой data: — скобка добавлена. Поведение приложения не менялось.
//
// L3-routerai-video-load: готовое видео RouterAI отдается ТОЛЬКО через
// content-эндпоинт {base}/videos/{id}/content, требующий
// Authorization: Bearer (доки routerai.ru «Генерация видео», шаг
// «Скачивание»). Раньше GenCompleted нес эту ссылку как remoteUrl
// («показ сразу по ссылке», V8), а сетевой VideoPlayerController не умеет
// прикладывать заголовки: его GET без Bearer отвечал 401, плеер не
// инициализировался — карточка «Не удалось загрузить видео» при живой
// и оплаченной задаче. Теперь ссылки с авторизационными заголовками
// скачиваются ДО показа, и GenCompleted нес ЛОКАЛЬНЫЙ файл
// (remoteUrl пуст — исторический путь видео, как до V8). Тесты L3:
//  - L3-T-VIDEO-LOADS — поллинг → completed + байты content →
//    видео материализуется; карточка с локальным файлом не «failed»;
//  - L3-T-RETRY-NO-REPOST — retry карточки переинициализирует плеер
//    без нового POST /videos; резюм после неудачного скачивания
//    продолжает ТУ ЖЕ задачу (нет нового POST, нет двойной оплаты);
//  - L3-T-ERROR-STAGE — ошибка называет стадию (скачивание vs задача).
//
// R-MEDIA-1-T-VIDEO обновлен под новое поведение: GenCompleted с
// localPath (а не remoteUrl content-эндпоинта) и без MediaLocalReady.
//
// A2-4-retry: добавлены проверки, что готовая ссылка берётся из
// unsigned_urls (а не polling_url), fallback контента несёт ?index=0,
// прямой completed-результат скачивает content URL, а ошибка скачивания
// называет стадию «загрузка файла» И причину (без голого HTTP).
//
// L3-routerai-video-load-heal1 (лог CI run 47700733785, шаг 9 Analyze
// Code, ошибки ТОЛЬКО в ЭТОМ файле — extends_non_class,
// undefined VideoPlayerPlatform/DataSource/VideoEvent/VideoEventType):
// классы платформенного интерфейса плеера (VideoPlayerPlatform,
// DataSource, VideoEvent, VideoEventType) НЕ экспортируются основным
// пакетом package:video_player/video_player.dart — они живут в
// video_player_platform_interface (тот же источник, что в зеленом
// g1_video_player_test). Импорт заменен на платформенный интерфейс;
// сам тест и проверяемое поведение не изменились — все ошибки были
// следствием неразрешенного extends.
//
// L3-routerai-video-load-heal2 (лог CI run 47700999717, шаг 9 Analyze
// Code, ошибки ТОЛЬКО в ЭТОМ файле):
//  1) undefined_named_parameter 'width'/'height' у VideoEvent (359:9,
//     360:9): у VideoEvent платформенного интерфейса НЕТ полей width и
//     height — размер передается полем size типа Size. Проверяемое
//     поведение тестов размер события не использует (карточка сама
//     фоллбэчится на 16/9) — параметры удалены, событие нес
//     eventType и duration, которые анализатор подтвердил валидными;
//  2) override_on_non_overriding_member 'position' (366:20): в этом
//     разрешении video_player_platform_interface у VideoPlayerPlatform
//     НЕТ члена position(int) — прежний @override ссылался на
//     несуществующий член базового класса. Аннотация снята, метод
//     оставлен: если член интерфейса существует с этой сигнатурой, он
//     по-прежнему неявно переопределяется (поведение то же); если не
//     существует — вызовов из тестируемого пути нет.
// Сам тест и проверяемое поведение не изменились.
//
// L3-fix-runtests (лог CI run 47701349551, шаг 10 Run tests:
// «10:07 +224 -2: Some tests failed» — падают виджет-тесты L3 вокруг
// VideoPlayerCard, проверяемые expect'ы верны):
//  1) L3-T-RETRY-NO-REPOST: а) необработанное исключение google_fonts
//     «Exception: Failed to load font with url: https://fonts.gstatic.com/
//     s/a/fc344...ttf» (JetBrainsMono-Regular) — выброшено и «running
//     a test», и «after the test had completed»: подписи карточки видео
//     рендерятся через fontStyle(settings.codeFont), google_fonts
//     пытается ДОСТАТЬ шрифт по сети, но в ЭТОМ наборе
//     HttpOverrides.global = _StubHttpOverrides — ЛЮБОЙ HTTP (включая
//     fonts.gstatic.com) уходит в заглушку и получает 500;
//     б) «A RenderFlex overflowed by 256 pixels on the bottom» — Column
//     в lib/widgets/video_player_card.dart: фейк-платформа не сообщала
//     Size в событии initialized, у контроллера вырожденный aspectRatio
//     1.0 (он «валиден» и НЕ заменяется фоллбэком 16/9) — высота видео
//     798px при доступных 598px.
//  2) L3-T-VIDEO-LOADS (UI) — тот же виджет и та же фикстура, те же
//     причины (второе падение счетчика «-2»).
// Обе причины — тестовое окружение, а не продакшен: у реальной
// платформы размер в событии initialized приходит ВСЕГДА, а вне заглушенного HTTP
// шрифт скачивается штатно. Фикс: а) фейк отдаёт size: Size(1920, 1080)
// в событии initialized — детерминированные 16:9, как у реальной
// платформы; б) GoogleFonts.config.allowRuntimeFetching = false в
// setUpAll — документированный способ тестировать google_fonts без
// сети (шрифт тихо подменяется fallback'ом, проверки не затрагиваются).
// Продакшен не менялся, проверяемые утверждения не ослаблены.
//
// L3-fix-runtests-heal1 (лог CI run 47706147407, шаг 10 Run tests:
// «10:33 +222 -2: Some tests failed» — два падения, оба — свойства САМОГО
// теста, продакшен не тронут):
//  1) L3-T-VIDEO-LOADS (UI): TimeoutException «Test timed out after
//     10 minutes». Тест делал РЕАЛЬНЫЙ ввод-вывод
//     (Directory.systemTemp.createTemp + File.writeAsBytes) прямо в теле
//     testWidgets: в fake-async testWidgets реальный ввод-вывод НЕ
//     завершается никогда (документированное поведение testWidgets/
//     tester.runAsync; тот же факт зафиксирован в зеленом
//     g1_video_player_test.dart: «дисковая запись фоллбэка — реальный
//     I/O и не завершается в fake-async между окнами runAsync»).
//     Первый await зависел навсегда, тест тайм-аутил через 10 минут,
//     его finally никогда не выполнялся. Фикс: создание и запись файла —
//     в окне tester.runAsync; проверяемые утверждения не менялись.
//  2) L3-T-RETRY-NO-REPOST: UnimplementedError «init() has not been
//     implemented» из VideoPlayerPlatform.init, вызванного через
//     VideoPlayerController.dispose (стек лога: init <-
//     _videoPlayerPlatform <- dispose), выброшено «после завершения
//     теста». Причина: teardown-удаление дерева выполнялось фреймворком
//     ПОСЛЕ восстановления VideoPlayerPlatform.instance на дефолтную
//     (unimplemented) реализацию в finally, а dispose живого контроллера
//     обращается к платформенному интерфейсу. Фикс: перед восстановлением
//     instance дерево снимается явно (pumpWidget(SizedBox.shrink)) —
//     контроллер dispose'ится и таймеры контролов отменяются при ещё
//     живом фейке. Тот же teardown добавлен в L3-T-VIDEO-LOADS (UI).
//     Проверяемые утверждения не ослаблены.
//
// L3-fix-runtests-heal2 (лог CI run 47708064897, шаг Analyze Code,
// единственный error — unchecked_use_of_nullable_value на `dir.path` в
// L3-T-VIDEO-LOADS (UI)): tester.runAsync<T> объявлен как
// Future<T?> — результат компилятор считает nullable. В реальном запуске
// runAsync НЕ завершается null (колбэк завершается почти мгновенно,
// таймаут — 10 минут), поэтому добавлен `!`. Тест и проверяемые
// утверждения не изменились.
//
// L3-fix2-runtests (лог CI run 47708634505, шаг 10 Run tests при ЗЕЛЁНОМ
// Analyze Code: «00:48 +224 -2: Some tests failed» — падают РОВНО два
// виджет-теста этого файла, оба с одним и тем же исключением):
//  1) L3-T-VIDEO-LOADS (UI) — UnimplementedError «init() has not been
//     implemented», выброшен «but after the test had completed»;
//     стек: VideoPlayerPlatform.init (video_player_platform_interface)
//     <- _videoPlayerPlatform (video_player.dart:35) <-
//     VideoPlayerController.dispose (video_player.dart:574).
//  2) L3-T-RETRY-NO-REPOST — тот же UnimplementedError из dispose,
//     выброшен ДВАЖДЫ (по числу контроллеров этого теста: упавший на
//     первой попытке + переинициализированный retry-контроллер).
// Причина — механика САМОГО пакета video_player (сверено с исходником
// flutter/packages): его внутренний геттер _videoPlayerPlatform при
// КАЖДОМ обнаружении смены VideoPlayerPlatform.instance вызывает у
// НОВОГО экземпляра init() («This will clear all open videos on the
// platform when a full restart is performed»). Heal1 в finally
// восстанавливал instance на ДЕФОЛТНУЮ реализацию после
// pumpWidget(shrink) + pump(50ms), но dispose живого контроллера —
// асинхронный и НЕ ожидается продакшен-кодом (State.dispose не может
// await, video_player_card.dart делает c.dispose() без ожидания), поэтому
// продолжение dispose доходит до платформенного геттера УЖЕ ПОСЛЕ
// восстановления дефолта: смена fake -> default -> default.init() ->
// UnimplementedError. pump-окно teardown здесь принципиально не помогает:
// незавершённые продолжения dispose фреймворк разруливает после конца
// теста, когда instance уже дефолтный. Продакшен не виноват: у реальной
// платформы init() реализован и легален.
// Фикс (тестовое окружение): дефолтная платформа в ЭТОМ файле вообще не
// становится активной — в setUpAll устанавливается общий suite-fake
// VideoPlayerPlatform.instance = _FakeVideoPlatform() и НИКОГДА не
// восстанавливается на дефолт; per-test фейки (в т.ч. failFirstCreates)
// восстанавливаются на suite-fake. Любой поздний (после конца теста)
// доступ к платформе получает фейк с no-op init()/dispose() — смена
// экземпляра по-прежнему вызывает init() у НОВОГО экземпляра, но теперь
// это всегда фейк. Файл изолирован: flutter test исполняет каждый
// тест-файл в собственном isolate, утечки в другие наборы (g1 и др. со
// своими фейками) нет. pumpWidget(SizedBox.shrink) в teardown сохранён:
// он снимает дерево и отменяет таймеры карточки при живом фейке.
// Проверяемые утверждения не ослаблены, продакшен не менялся.
//
// A2-10: медиа-стоимость RouterAI — валюта. usage медиа-ответов
// RouterAI сообщает cost БЕЗ валюты (все цены — в рублях, R-COST-1).
// Исполнители передают providerCurrency: 'RUB' в MessageCost.fromUsage
// (создание RouterAI-задачи, опрос статуса, синхронный /images), поэтому:
//  - фактическая стоимость под медиа показывает «1,88 ₽» (символ ₽
//    появляется; факт — без «≈», отображение по единой политике
//    L10-money-format);
//  - итог чата (Chat.totalCost через _addKnownRub, который принимает
//    только RUB) включает медиа-суммы RouterAI;
//  - оценка каталога той же суммы выглядит единообразно: «≈ 1,88 ₽
//    за запрос» (цена секунды × длительность — устоявшийся формат
//    CostEstimator для second-единицы).
//
// A2-10-heal1 (лог CI run 49000198066, шаг 10 Run tests, единственное
// падение — A2-10-T-RUB на 691:5, «Expected: '≈ 1,88 ₽' / Actual:
// '≈ 1,88 ₽ за запрос'»): ожидание formatted оценки каталога не учитывало
// устоявшийся контракт CostEstimator (R-COST-1): для единицы 'second'
// оценка считается «цена за секунду × длительность» и formatted
// ВКЛЮЧАЕТ метку единицы — «≈ 1,88 ₽ за запрос» (тот же формат
// _estimateFlatMediaPrice: «от ≈ X ₽ за запрос»). Формат не выдумывает
// «за изображение» и не теряет единицу — она важна пользователю.
// Ожидание приведено к фактическому формату; факт (MessageCost.formatted)
// — без «≈» и без метки единицы (раньше показывал полную точность
// «1,875 ₽», после L10-money-format — «1,88 ₽», см. ниже).
//
// L10-money-format-fix-tests (лог CI run 49053967541, шаг 10 Run tests,
// падение A2-10-T-RUB на 747:5 — «Expected: '1,875 ₽' / Actual:
// '1,88 ₽'»): причина — в САМОМ тесте. Два ожидания факта (синхронная
// картинка и видео) написаны ДО L10-money-format и цементировали
// устаревший формат «полной точности». Формат факта давно единый
// (CurrencyFormat.amountText): суммы от 0,01 — ровно два знака,
// поэтому 1.875 отображается как «1,88 ₽». Продакшен верен спецификации,
// обновлены только ожидания и описание теста; сила проверок не
// ослаблена: сумма (cost == 1.875), валюта RUB и отсутствие «≈»
// проверяются по-прежнему точно.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// ignore: avoid_relative_lib_imports
import '../lib/core/generation/active_jobs_store.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/async_job_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_event.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/generation_request.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/images_api_executor.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/parameter_translator.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/models/cost_estimate.dart';
// ignore: avoid_relative_lib_imports
import '../lib/services/chat_service.dart';
// ignore: avoid_relative_lib_imports
import '../lib/widgets/video_player_card.dart';

// ---------- перехват HTTP (пакет http и Dio ходят через dart:io) ----------

typedef _RouteHandler = Future<_StubReply> Function(_RecRequest req);

class _RecRequest {
  final String method;
  final String url;
  final Map<String, String> headers;
  final String body;
  const _RecRequest(this.method, this.url, this.headers, this.body);
}

class _StubReply {
  final int statusCode;
  final Object body; // String либо List<int>
  final Map<String, String> headers;
  const _StubReply(this.statusCode, this.body, {this.headers = const {}});
}

_RouteHandler? _handler;
final List<_RecRequest> _sent = <_RecRequest>[];

class _StubHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _StubHttpClient();
}

class _StubHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _StubRequest(method, url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final k = name.toLowerCase();
    final existing = values[k];
    values[k] = existing == null ? value.toString() : '$existing, $value';
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  void removeAll(String name) {
    values.remove(name.toLowerCase());
  }

  @override
  void remove(String name, Object value) {
    final k = name.toLowerCase();
    if (values[k] == value) values.remove(k);
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    values.forEach((k, v) => action(k, <String>[v]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubRequest implements HttpClientRequest {
  final String _method;
  final Uri _uri;
  final _StubHttpHeaders _headers = _StubHttpHeaders();
  final BytesBuilder _buffer = BytesBuilder();
  final Completer<HttpClientResponse> _done = Completer<HttpClientResponse>();
  bool _dispatched = false;

  _StubRequest(this._method, this._uri);

  Future<HttpClientResponse> _dispatch() async {
    if (_dispatched) return _done.future;
    _dispatched = true;
    final raw = _buffer.takeBytes();
    final body = utf8.decode(raw, allowMalformed: true);
    final rec = _RecRequest(
      _method,
      _uri.toString(),
      Map<String, String>.of(_headers.values),
      body,
    );
    _sent.add(rec);
    final h = _handler;
    _StubReply reply;
    if (h == null) {
      reply = const _StubReply(500, 'no handler');
    } else {
      try {
        reply = await h(rec);
      } catch (e) {
        reply = _StubReply(500, 'handler error: $e');
      }
    }
    final bytes = reply.body is String
        ? utf8.encode(reply.body as String)
        : List<int>.of(reply.body as List<int>);
    _done.complete(_StubResponse(reply.statusCode, bytes, reply.headers));
    return _done.future;
  }

  @override
  HttpHeaders get headers => _headers;
  @override
  String get method => _method;
  @override
  Uri get uri => _uri;

  @override
  void add(List<int> data) => _buffer.add(data);

  @override
  void write(Object? obj) => _buffer.add(utf8.encode(obj.toString()));

  @override
  Future addStream(Stream<List<int>> stream) async {
    await for (final d in stream) {
      _buffer.add(d);
    }
  }

  @override
  Future<HttpClientResponse> close() => _dispatch();

  @override
  Future<HttpClientResponse> get done => _done.future;

  @override
  Future<HttpClientResponse> flush() => _done.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubResponse extends Stream<List<int>> implements HttpClientResponse {
  final int statusCode;
  final _StubHttpHeaders _headers;
  final List<int> _body;

  _StubResponse(this.statusCode, List<int> body, Map<String, String> headers)
      : _body = body,
        _headers = _StubHttpHeaders() {
    headers.forEach((k, v) => _headers.set(k, v));
  }

  @override
  HttpHeaders get headers => _headers;
  @override
  String get reasonPhrase => statusCode >= 200 && statusCode < 300 ? 'OK' : 'Error';
  @override
  int get contentLength => _body.length;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => true;
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  StreamSubscription<List<int>> listen(void Function(List<int> data)? onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    final c = StreamController<List<int>>();
    c.add(_body);
    c.close();
    return c.stream.listen(onData,
        onError: onError, onDone: onDone, cancelOnError: cancelOnError ?? false);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

// ---------- фикстуры ----------

final Uint8List _pngBytes = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // подпись PNG
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x8C,
  0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
  0xAE, 0x42, 0x60, 0x82,
]);

final String _pngDataUrl =
    'data:image/png;base64,${base64Encode(_pngBytes)}';

final Uint8List _mp4Bytes = Uint8List.fromList(<int>[
  0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, // 'ftyp' на смещении 4
  0x6D, 0x70, 0x34, 0x32, 0x00, 0x00, 0x00, 0x00,
  for (int i = 0; i < 48; i++) 0x00,
]);

/// L3-routerai-video-load: подмена VideoPlayerPlatform для виджет-тестов
/// карточки видео (тот же прием, что в g1_video_player_test). create может
/// «упасть» первые [failFirstCreates] раз — имитация неудачной загрузки;
/// повтор (_retry) переинициализирует плеер, и следующая попытка успешна.
class _FakeVideoPlatform extends VideoPlayerPlatform {
  final int failFirstCreates;
  int createCalls = 0;

  _FakeVideoPlatform({this.failFirstCreates = 0});

  @override
  Future<void> init() async {}

  @override
  Future<int> create(DataSource dataSource) async {
    createCalls++;
    if (createCalls <= failFirstCreates) {
      throw Exception('fixture: player init failed');
    }
    return 1000 + createCalls;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int textureId) {
    return Stream<VideoEvent>.fromIterable(<VideoEvent>[
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 3),
        // L3-fix-runtests: реальная платформа ВСЕГДА сообщает размер
        // готового видео в событии initialized. Фейк без size давал
        // вырожденный aspectRatio контроллера (1.0), который карточка
        // не заменяет фоллбэком 16/9 — Column переполнялся на 256px
        // (CI run 47701349551) и ронял тест ошибкой лейаута.
        // 1920x1080 — детерминированные 16:9.
        size: const Size(1920, 1080),
      ),
    ]);
  }

  // L3-routerai-video-load-heal2: @override снят — в этом разрешении
  // video_player_platform_interface у VideoPlayerPlatform нет члена
  // position(int) (warning override_on_non_overriding_member, 366:20).
  // Метод сохранен как собственный: если член интерфейса существует
  // с той же сигнатурой, он по-прежнему неявно переопределяется —
  // поведение фейка не меняется; если не существует — вызовов из
  // тестируемого пути нет.
  Future<Duration> position(int textureId) async => Duration.zero;

  @override
  Widget buildView(int textureId) => const SizedBox.expand();

  @override
  Future<void> dispose(int textureId) async {}

  @override
  Future<void> play(int textureId) async {}

  @override
  Future<void> pause(int textureId) async {}

  @override
  Future<void> setLooping(int textureId, bool looping) async {}

  @override
  Future<void> setVolume(int textureId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int textureId, double speed) async {}

  @override
  Future<void> seekTo(int textureId, Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    // Члены интерфейса других версий video_player: методы завершаются
    // пустым Future — в проверяемом пути они не вызываются.
    if (invocation.isMethod) return Future<void>.value();
    return super.noSuchMethod(invocation);
  }
}

Future<List<T>> _drain<T>(Stream<T> s) async {
  final out = <T>[];
  await for (final e in s) {
    out.add(e);
  }
  return out;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    // L3-fix-runtests: в этом наборе HttpOverrides.global =
    // _StubHttpOverrides — ЛЮБОЙ HTTP, включая google_fonts-загрузку
    // JetBrainsMono-Regular для подписей карточки видео, уходит в
    // заглушку и получает 500; google_fonts бросал необработанное
    // исключение и ронял виджет-тесты L3 (CI run 47701349551),
    // даже когда собственные expect'ы верны. Документированный способ
    // тестировать google_fonts без сети — запретить runtime-fetching:
    // шрифт тихо подменяется fallback'ом, рендер и проверки не меняются.
    GoogleFonts.config.allowRuntimeFetching = false;
    // L3-fix2-runtests: базовый suite-fake платформы устанавливается на
    // весь набор и НИКОГДА не заменяется дефолтом (см. шапку). Дефолтная
    // VideoPlayerPlatform бросает UnimplementedError из init(); пакет
    // video_player вызывает init() у НОВОГО экземпляра при каждой смене
    // instance, поэтому восстановление дефолта в finally (heal1) роняло
    // тесты незавершёнными dispose живых контроллеров. Поздний доступ
    // (после конца теста) теперь всегда получает фейк с no-op init().
    VideoPlayerPlatform.instance = _FakeVideoPlatform();
    final dir = await Directory.systemTemp.createTemp('r_media_1');
    final tempRoot = dir.path;
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempRoot,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HttpOverrides.global = _StubHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
    // L3-fix2-runtests: VideoPlayerPlatform.instance намеренно НЕ
    // восстанавливается на дефолт — см. комментарий в setUpAll.
  });

  setUp(() {
    _sent.clear();
    _handler = null;
  });

  test('R-MEDIA-1-T-IMAGE: синхронный POST /api/v1/images с '
      'input_references, b64_json материализуется, usage.cost доходит', () async {
    _handler = (req) async {
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{
          'created': 1764000000,
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
          ],
          'usage': <String, dynamic>{'cost': 3.4},
        }),
      );
    };

    final events = await _drain(
      ImagesApiExecutor(aspectRatio: '16:9').run(
        const GenerationRequest(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'test-key',
          model: 'recraft/recraft-v4-pro',
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'нарисуй кота'},
          ],
          parameters: <String, dynamic>{
            'aspect_ratio': '16:9',
            'images': <String>['data:image/png;base64,QUFB'],
          },
          stream: false,
        ),
      ),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty);

    // Ровно один запрос — синхронный эндпоинт /images, без перебора
    // путей и без /media.
    expect(_sent, hasLength(1));
    final req = _sent.single;
    expect(req.method, 'POST');
    expect(req.url, 'https://routerai.ru/api/v1/images');

    final body = jsonDecode(req.body) as Map<String, dynamic>;
    expect(body['model'], 'recraft/recraft-v4-pro');
    expect(body['prompt'], 'нарисуй кота');
    expect(body['n'], 1);
    expect(body.containsKey('input'), isFalse,
        reason: 'RouterAI — плоское тело без обертки input');
    expect(body.containsKey('async'), isFalse);
    expect(body['input_references'], <dynamic>[
      <String, dynamic>{
        'type': 'image_url',
        'image_url': <String, dynamic>{'url': 'data:image/png;base64,QUFB'},
      },
    ]);

    // Материализация: b64_json -> локальный файл, usage.cost -> GenCompleted.
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.kind, 'image');
    expect(completed.single.localPath, isNotEmpty);
    expect(completed.single.cost, isNotNull);
    final deltas = events
        .whereType<GenerationDelta>()
        .where((d) => d.content.isNotEmpty)
        .toList();
    expect(deltas, isNotEmpty);
    expect(deltas.last.content, contains('![изображение](file://'));
  });

  test('A2-10-T-RUB: медиа RouterAI с usage.cost получают валюту RUB — '
      'formatted показывает «1,88 ₽» (факт без «≈»), итог чата включает '
      'медиа-суммы через MessageCost.currency == RUB', () async {
    // A2-10-T-FMT: оценка каталога той же суммы — «≈ 1,88 ₽ за запрос»
    // (два знака и «≈», метка единицы second × длительность — устоявшийся
    // формат CostEstimator), факт — «1,88 ₽» (единый формат L10, без «≈»).
    final estimate = CostEstimator.estimate(
      modelId: 'bytedance/seedance-2.0',
      prompt: 'a2-10',
      mediaParams: <String, dynamic>{
        'video_pricing_raw': <dynamic>[
          <String, dynamic>{
            'unit': 'second',
            'variant': null,
            'price': 0.46875,
          },
        ],
        'resolution_default': '1K',
      },
      durationSeconds: 4,
      hasVideo: true,
    );
    expect(estimate.isKnown, isTrue);
    expect(estimate.currency, 'RUB');
    // A2-10-heal1: formatted оценки каталога для second-единицы несёт
    // метку «за запрос» — контракт CostEstimator (R-COST-1), факт этого
    // не имеет.
    expect(estimate.formatted, '≈ 1,88 ₽ за запрос');

    // 1) Синхронная картинка RouterAI: usage {cost: 1.875} без валюты.
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/images')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'b64_json': base64Encode(_pngBytes)},
            ],
            'usage': <String, dynamic>{'cost': 1.875},
          }),
        );
      }
      return _StubReply(404, '{}');
    };
    final imageEvents = await _drain(
      ImagesApiExecutor(aspectRatio: '1:1').run(
        const GenerationRequest(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'test-key',
          model: 'recraft/recraft-v4-pro',
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'a2-10 image'},
          ],
          parameters: <String, dynamic>{},
          stream: false,
        ),
      ),
    );
    expect(imageEvents.whereType<GenerationFailure>(), isEmpty);
    final imgDone = imageEvents.whereType<GenCompleted>().single;
    expect(imgDone.cost, isNotNull);
    expect(imgDone.cost!.currency, 'RUB',
        reason: 'A2-10: подключение RouterAI знает, что цена в рублях');
    expect(imgDone.cost!.cost, 1.875);
    // L10-money-format-fix-tests: факт отображается по единой политике
    // L10 — два знака от копейки — и НЕ несёт «≈». Сырая сумма 1.875
    // сохраняется без округления (см. expect выше).
    expect(imgDone.cost!.formatted, '1,88 ₽');

    // 2) Видео RouterAI: usage приходит в completed-ответе опроса.
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_10_rub',
            'status': 'pending',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_a2_10_rub')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_10_rub',
            'status': 'completed',
            'progress': 100,
            'url': 'https://cdn.example.com/a2_10_rub.mp4',
            'usage': <String, dynamic>{'cost': 1.875},
          }),
        );
      }
      return _StubReply(404, '{}');
    };
    final videoEvents = await _drain(
      AsyncJobExecutor().run(
        const GenerationRequest(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'test-key',
          model: 'bytedance/seedance-2.0',
          messages: <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'a2-10 video'},
          ],
          stream: false,
        ),
      ),
    );
    expect(videoEvents.whereType<GenerationFailure>(), isEmpty);
    final vidDone = videoEvents.whereType<GenCompleted>().single;
    expect(vidDone.cost, isNotNull);
    expect(vidDone.cost!.currency, 'RUB',
        reason: 'A2-10: опрос RouterAI получает валюту RUB от подключения');
    expect(vidDone.cost!.cost, 1.875);
    expect(vidDone.cost!.formatted, '1,88 ₽');
  });

  test('R-MEDIA-1-T-CHAT-IMAGE: modalities ["image","text"], картинки из '
      'message.images и delta.images отображаются при content: null',
      () async {
    _handler = (req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      if (body['stream'] == true) {
        // R-MEDIA-1-three-routes-heal2: каждый событийный JSON — ОДНОЙ
        // строкой data: (как у реальных провайдеров). Прежняя фикстура
        // разрезала дельту \n внутри JSON — LineSplitter отдавал две
        // строки (обрыв JSON + остаток без 'data:'), delta.images не
        // разбирался, контент оставался пустым.
        //
        // R-MEDIA-1-fix-runtests: heal2-строка сама была битым JSON —
        // не хватало закрывающей скобки корневого объекта ('}}]}}]'
        // вместо '}}]}}]}'), jsonDecode падал с FormatException,
        // проглатывавшимся catch (_) в _roundOnce, и delta.images
        // снова не разбирался. Каждая строка ниже — ВАЛИДНЫЙ JSON
        // (скобки сходятся), как у реальных провайдеров.
        final sse = 'data: {"choices":[{"index":0,"delta":{"content":null,'
                '"images":[{"type":"image_url","image_url":{"url":"$_pngDataUrl"}}]}}]}\n\n'
                'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],'
                '"usage":{"cost":1.5}}\n\n'
                'data: [DONE]\n\n';
        return _StubReply(200, sse, headers: const {
          'content-type': 'text/event-stream',
        });
      }
      return _StubReply(
        200,
        jsonEncode(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'index': 0,
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': null,
                'images': <dynamic>[
                  <String, dynamic>{
                    'type': 'image_url',
                    'image_url': <String, dynamic>{'url': _pngDataUrl},
                  },
                ],
              },
              'finish_reason': 'stop',
            },
          ],
          'usage': <String, dynamic>{'cost': 1.5},
        }),
      );
    };

    // 1) Обычный ответ: content: null, картинка в message.images.
    final chunks1 = await _drain(ChatService().sendMessage(
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'google/gemini-2.5-flash-image',
      messages: const <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'Нарисуй закат над горами'},
      ],
      stream: false,
    ));
    final text1 = chunks1.map((c) => c.content).join();
    expect(text1, contains('![изображение]('));

    // 2) Потоковый ответ: content: null, картинка в delta.images.
    final chunks2 = await _drain(ChatService().sendMessage(
      baseUrl: 'https://routerai.ru/api/v1',
      apiKey: 'test-key',
      model: 'google/gemini-2.5-flash-image',
      messages: const <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'Нарисуй закат над горами'},
      ],
      stream: true,
    ));
    final text2 = chunks2.map((c) => c.content).join();
    expect(text2, contains('![изображение]('));

    // Тело запроса: modalities ["image","text"] в обоих раундах.
    final chatReqs = _sent
        .where((r) => r.url.contains('/chat/completions'))
        .toList();
    expect(chatReqs, hasLength(2));
    for (final r in chatReqs) {
      expect(Uri.parse(r.url).path, endsWith('/chat/completions'));
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      expect(body['modalities'], <String>['image', 'text']);
    }

    // Стоимость ответа доходит до чата (usage.cost, ₽).
    final usages = chunks1.where((c) => c.usage != null).toList();
    expect(usages, isNotEmpty);
    expect(usages.last.usage!['cost'], 1.5);
  });

  test('R-MEDIA-1-T-VIDEO: POST /api/v1/videos с плоским телом (duration int), '
      'опрос GET /videos/{id}, скачивание /content с Authorization, '
      'готовый ролик приходит ЛОКАЛЬНЫМ файлом (L3-routerai-video-load)',
      () async {
    var polls = 0;
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_routerai_1',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_routerai_1',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_routerai_1')) {
        polls++;
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_routerai_1',
            'status': 'completed',
            'progress': 100,
            // A2-4-retry: реальная форма completed-ответа RouterAI —
            // polling_url (адрес статуса) стоит ПЕРЕД unsigned_urls
            // (реальным адресом контента).
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_routerai_1',
            'unsigned_urls': <String>[
              'https://routerai.ru/api/v1/videos/job_routerai_1/content?index=0',
            ],
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_routerai_1/content')) {
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(
        404,
        jsonEncode(<String, dynamic>{
          'error': <String, dynamic>{'message': 'unexpected $req.method $path'},
        }),
      );
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'полет над горами'},
        ],
        parameters: <String, dynamic>{
          'duration': 4,
          'resolution': '720p',
        },
        stream: false,
      )),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty,
        reason: 'все события генерации должны завершиться без ошибок');

    // Создание: ровно один POST строго на /videos (без перебора /media
    // и /videos/generations).
    final posts = _sent
        .where((r) => r.method == 'POST')
        .toList();
    expect(posts, hasLength(1));
    expect(Uri.parse(posts.single.url).path, endsWith('/api/v1/videos'));

    final body = jsonDecode(posts.single.body) as Map<String, dynamic>;
    expect(body['model'], 'bytedance/seedance-2.0');
    expect(body['prompt'], 'полет над горами');
    // duration — строго int, без обертки input и без async.
    expect(body['duration'], 4);
    expect(body['duration'], isA<int>());
    expect(body.containsKey('input'), isFalse);
    expect(body.containsKey('async'), isFalse);
    expect((body['resolution'] as String?) ?? '', isNotEmpty);

    // Опрос: строго GET /videos/{id}, без обращений к /media.
    final statusGets = _sent
        .where((r) =>
            r.method == 'GET' &&
            !Uri.parse(r.url).path.endsWith('/content'))
        .toList();
    expect(statusGets, isNotEmpty);
    expect(
      statusGets.every(
        (r) => Uri.parse(r.url).path.endsWith('/videos/job_routerai_1'),
      ),
      isTrue,
    );
    expect(polls, statusGets.length);
    expect(
      _sent.any((r) => Uri.parse(r.url).path.contains('/media')),
      isFalse,
    );

    // L3-routerai-video-load: готовое видео без прямой ссылки скачивается
    // через /content с Authorization: Bearer и отдается в чат ЛОКАЛЬНЫМ
    // файлом — плееру не передается content-ссылка, требующая Bearer.
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.localPath, isNotEmpty);
    expect(File(completed.single.localPath).lengthSync(), _mp4Bytes.length);
    expect(completed.single.remoteUrl, isEmpty,
        reason: 'ссылка content требует Authorization — плееру она '
            'не отдается, чат получает локальный файл');
    expect(events.whereType<MediaLocalReady>(), isEmpty,
        reason: 'фоновое донесение MediaLocalReady не нужно: '
            'файл уже в GenCompleted');
    final contentReqs = _sent
        .where((r) => Uri.parse(r.url).path.endsWith('/content'))
        .toList();
    expect(contentReqs, hasLength(1));
    expect(contentReqs.single.headers['authorization'], 'Bearer test-key');
    expect(
      Uri.parse(contentReqs.single.url).queryParameters['index'],
      '0',
      reason: 'A2-4-retry: скачивание идёт по unsigned_urls[0] (?index=0), '
          'а не по polling_url',
    );
  });

  test('A2-4-T-UNSIGNED: completed с polling_url и unsigned_urls — видео '
      'скачивается по unsigned_urls[0] с Authorization', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_unsigned',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_unsigned',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_a2_unsigned')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_unsigned',
            'status': 'completed',
            'progress': 100,
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_unsigned',
            'unsigned_urls': <String>[
              'https://routerai.ru/api/v1/videos/job_a2_unsigned/content?index=0',
            ],
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_a2_unsigned/content')) {
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'unsigned_urls'},
        ],
        stream: false,
      )),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty);
    final contentReqs = _sent
        .where((r) => Uri.parse(r.url).path.endsWith('/content'))
        .toList();
    expect(contentReqs, hasLength(1));
    expect(Uri.parse(contentReqs.single.url).queryParameters['index'], '0');
    expect(contentReqs.single.headers['authorization'], 'Bearer test-key');

    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.localPath, isNotEmpty);
    expect(File(completed.single.localPath).lengthSync(), _mp4Bytes.length);
    expect(completed.single.remoteUrl, isEmpty);
  });

  test('A2-4-T-FALLBACK: completed без URL — fallback content?index=0 '
      '(а не голый /content)', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_fallback',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_fallback',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_a2_fallback')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_fallback',
            'status': 'completed',
            'progress': 100,
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_a2_fallback/content')) {
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'fallback index 0'},
        ],
        stream: false,
      )),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty);
    final contentReqs = _sent
        .where((r) => Uri.parse(r.url).path.endsWith('/content'))
        .toList();
    expect(contentReqs, hasLength(1));
    expect(
      Uri.parse(contentReqs.single.url).path,
      endsWith('/videos/job_a2_fallback/content'),
    );
    expect(Uri.parse(contentReqs.single.url).queryParameters['index'], '0',
        reason: 'fallback должен нести ?index=0, а не голый /content');
    expect(
      events.whereType<GenCompleted>().single.localPath,
      isNotEmpty,
    );
  });

  test('A2-4-T-DIRECT: создание со status completed — directUrl берётся из '
      'unsigned_urls, а не polling_url', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_direct',
            'status': 'completed',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_direct',
            'unsigned_urls': <String>[
              'https://routerai.ru/api/v1/videos/job_a2_direct/content?index=0',
            ],
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_a2_direct/content')) {
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'direct completed'},
        ],
        stream: false,
      )),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty);
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.localPath, isNotEmpty);
    expect(File(completed.single.localPath).lengthSync(), _mp4Bytes.length);
    expect(completed.single.remoteUrl, isEmpty);

    // Прямой результат: ровно один POST и ровно один GET контента.
    final posts = _sent.where((r) => r.method == 'POST').toList();
    expect(posts, hasLength(1));
    final gets = _sent.where((r) => r.method == 'GET').toList();
    expect(gets, hasLength(1));
    expect(
      Uri.parse(gets.single.url).path
          .endsWith('/videos/job_a2_direct/content'),
      isTrue,
    );
    expect(
      Uri.parse(gets.single.url).path.endsWith('/videos/job_a2_direct'),
      isFalse,
      reason: 'polling_url (адрес статуса) не должен использоваться как видео',
    );
    expect(Uri.parse(gets.single.url).queryParameters['index'], '0');
  });

  test('A2-4-T-ERROR: 200 с JSON-телом вместо видео — карточка называет стадию '
      '«загрузка файла» и причину, запись сохранена, «Повторить» резюмит без '
      'нового POST', () async {
    var contentCalls = 0;
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_error',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_error',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_a2_error')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_a2_error',
            'status': 'completed',
            'progress': 100,
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_a2_error',
            'unsigned_urls': <String>[
              'https://routerai.ru/api/v1/videos/job_a2_error/content?index=0',
            ],
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_a2_error/content')) {
        contentCalls++;
        if (contentCalls == 1) {
          // Фейк: 200, но JSON статуса вместо видео.
          return _StubReply(
            200,
            jsonEncode(<String, dynamic>{
              'id': 'job_a2_error',
              'status': 'completed',
            }),
            headers: const {'content-type': 'application/json'},
          );
        }
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'ошибка скачивания'},
        ],
        stream: false,
      )),
    );

    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    final message = failures.single.error.message;
    expect(message, contains('загрузка файла'));
    expect(message, contains('не является видео'));
    expect(message, isNot(contains('HTTP')));
    expect(failures.single.jobId, 'job_a2_error');

    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == 'job_a2_error'), isTrue,
        reason: 'задача завершена и оплачена — запись сохранена для резюма');

    // «Повторить»: резюм той же задачи, без нового POST /videos.
    final postsBefore = _sent.where((r) => r.method == 'POST').length;
    final record = jobs.firstWhere((r) => r.jobId == 'job_a2_error');
    final resumed = await _drain(AsyncJobExecutor().resume(record));
    expect(resumed.whereType<GenerationFailure>(), isEmpty);
    final resumedCompleted = resumed.whereType<GenCompleted>().toList();
    expect(resumedCompleted, hasLength(1));
    expect(
      File(resumedCompleted.single.localPath).lengthSync(),
      _mp4Bytes.length,
    );
    expect(
      _sent.where((r) => r.method == 'POST').length,
      postsBefore,
      reason: 'резюм не создаёт новую задачу у провайдера',
    );
  });

  test('R-MEDIA-1-T-VIDEO-BODY: frame_images и input_references не '
      'смешиваются в одном теле; duration нормализуется в int', () {
    final bodyRefs = ParameterTranslator.toRouterAiVideoBody(
      'm',
      'p',
      <String, dynamic>{
        'duration': '4',
        'images': <String>['https://example.com/a.png'],
      },
    );
    expect(bodyRefs['duration'], 4);
    expect(bodyRefs['duration'], isA<int>());
    expect(bodyRefs['input_references'], isNotNull);
    expect(bodyRefs.containsKey('frame_images'), isFalse);

    final bodyFrames = ParameterTranslator.toRouterAiVideoBody(
      'm',
      'p',
      <String, dynamic>{
        'duration': 4,
        'frame_type': 'first_frame',
        'images': <String>['https://example.com/a.png'],
      },
    );
    expect(bodyFrames.containsKey('input_references'), isFalse);
    expect(bodyFrames['frame_images'], isNotNull);
  });

  test('L3-T-VIDEO-LOADS: поллинг -> completed + байты content -> видео '
      'материализуется в файл, стоимость не теряется', () async {
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_loads',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_l3_loads',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_l3_loads')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_loads',
            'status': 'completed',
            'progress': 100,
            'usage': <String, dynamic>{'cost': 2.5},
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_l3_loads/content')) {
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Девушка поднимает поезд'},
        ],
        stream: false,
      )),
    );

    expect(events.whereType<GenerationFailure>(), isEmpty);
    final completed = events.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    // Видео появляется в чате локальным файлом (карточка не «failed»),
    // стоимость задачи доходит до GenCompleted.
    expect(completed.single.localPath, isNotEmpty);
    expect(completed.single.remoteUrl, isEmpty);
    expect(completed.single.cost, isNotNull);
    expect(File(completed.single.localPath).lengthSync(), _mp4Bytes.length);
  });

  testWidgets('L3-T-VIDEO-LOADS (UI): карточка с локальным файлом '
      'инициализируется — нет «Не удалось загрузить видео»', (tester) async {
    // L3-fix-runtests-heal1: createTemp/writeAsBytes — реальный ввод-вывод;
    // в fake-async testWidgets он не завершается никогда (см. шапку) —
    // без окна runAsync тест висел все 10 минут и падал по
    // TimeoutException (CI run 47706147407), а его finally не выполнялся.
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('l3_card'),
    );
    // L3-fix-runtests-heal2: tester.runAsync<T> возвращает Future<T?> —
    // результат для анализатора nullable; в реальном запуске он не null
    // (см. шапку). `dir!` — единственное изменение этого теста.
    final f = File('${dir!.path}/vid_l3_local.mp4');
    await tester.runAsync(() => f.writeAsBytes(_mp4Bytes));

    // L3-fix2-runtests: `original` здесь — suite-fake из setUpAll, а не
    // дефолт (дефолт в этом файле не активируется никогда — см. шапку).
    final original = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _FakeVideoPlatform();
    try {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: VideoPlayerCard(source: f.path)),
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('Не удалось загрузить видео'), findsNothing,
          reason: 'локальный файл — источник плеера, карточка не failed');
      expect(find.byTooltip('Повторить'), findsNothing);
      expect(find.byTooltip('Скачать'), findsOneWidget);
    } finally {
      // L3-fix-runtests-heal1: VideoPlayerController.dispose обращается к
      // платформенному интерфейсу (VideoPlayerPlatform.init — см. стек
      // лога CI). Снимаем дерево сами, пока фейк жив: dispose контроллера
      // и отмена таймеров контролов проходят через фейк без ошибок.
      // L3-fix2-runtests: восстановление ниже возвращает SUITE-FAKE из
      // setUpAll, а не дефолт — незавершённый dispose живого контроллера,
      // дошедший до платформы уже после конца теста, получает no-op
      // init() фейка вместо UnimplementedError дефолта (CI run 47708634505).
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      VideoPlayerPlatform.instance = original;
    }
  });

  testWidgets('L3-T-RETRY-NO-REPOST: retry после неудачной загрузки '
      'переинициализирует плеер БЕЗ нового POST /videos', (tester) async {
    final platform = _FakeVideoPlatform(failFirstCreates: 1);
    // L3-fix2-runtests: `original` здесь — suite-fake из setUpAll, а не
    // дефолт (см. шапку и комментарий в L3-T-VIDEO-LOADS (UI)).
    final original = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    try {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: VideoPlayerCard(source: '/tmp/l3_retry_video.mp4'),
        ),
      ));
      await tester.pump();
      await tester.pumpAndSettle();

      // Первая попытка упала: карточка ошибки с кругом «Повторить».
      expect(find.text('Не удалось загрузить видео'), findsOneWidget);
      expect(find.byTooltip('Повторить'), findsOneWidget);
      expect(platform.createCalls, 1);
      // Нажатие retry — только переинициализация: POST /videos не делается
      // (нет новой задачи, нет двойной оплаты).
      await tester.tap(find.byTooltip('Повторить'));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(platform.createCalls, 2,
          reason: 'retry перезапускает initialize() — вторая попытка');
      expect(find.text('Не удалось загрузить видео'), findsNothing);
      expect(
        _sent.where((r) =>
            r.method == 'POST' &&
            Uri.parse(r.url).path.endsWith('/videos')),
        isEmpty,
        reason: 'retry карточки не создает новую задачу у провайдера',
      );
    } finally {
      // L3-fix-runtests-heal1: снимаем дерево ДО восстановления платформы —
      // dispose живого контроллера и отмена таймеров проходят при живом
      // фейке. L3-fix2-runtests: восстановление ниже возвращает SUITE-FAKE
      // из setUpAll, а не дефолт — оба незавершённых dispose этого теста
      // (упавший контроллер и переинициализированный) получают no-op
      // init() фейка вместо UnimplementedError дефолта (CI run 47708634505).
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      VideoPlayerPlatform.instance = original;
    }
  });

  test('L3-T-RETRY-NO-REPOST (resume): повтор после неудачного скачивания '
      'продолжает ТУ ЖЕ задачу — без нового POST /videos', () async {
    var contentCalls = 0;
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_resume',
            'status': 'pending',
            'polling_url':
                'https://routerai.ru/api/v1/videos/job_l3_resume',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_l3_resume')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_resume',
            'status': 'completed',
            'progress': 100,
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_l3_resume/content')) {
        contentCalls++;
        if (contentCalls == 1) {
          return _StubReply(401, jsonEncode(<String, dynamic>{
            'error': <String, dynamic>{'message': 'unauthorized'},
          }));
        }
        return _StubReply(200, _mp4Bytes, headers: const {
          'content-type': 'video/mp4',
        });
      }
      return _StubReply(404, '{}');
    };

    final events = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'резюм после 401'},
        ],
        stream: false,
      )),
    );
    final failures = events.whereType<GenerationFailure>().toList();
    expect(failures, hasLength(1));
    expect(failures.single.jobId, 'job_l3_resume');

    // Задача завершена и оплачена: запись СОХРАНЕНА для резюма.
    final jobs = await ActiveJobsStore.instance.loadAll();
    expect(jobs.any((r) => r.jobId == 'job_l3_resume'), isTrue);

    // «Повторить»: возобновление ТОЙ ЖЕ задачи — второй POST /videos
    // не выполняется, повторной оплаты нет.
    final record = jobs.firstWhere((r) => r.jobId == 'job_l3_resume');
    final resumeEvents =
        await _drain(AsyncJobExecutor().resume(record));
    final completed = resumeEvents.whereType<GenCompleted>().toList();
    expect(completed, hasLength(1));
    expect(completed.single.localPath, isNotEmpty);

    final posts = _sent.where((r) => r.method == 'POST').toList();
    expect(posts, hasLength(1),
        reason: 'нового POST /videos нет: задача не пересоздается');
    final jobsAfter = await ActiveJobsStore.instance.loadAll();
    expect(jobsAfter.any((r) => r.jobId == 'job_l3_resume'), isFalse,
        reason: 'успешное скачивание снимает запись задачи');
  });

  test('L3-T-ERROR-STAGE: ошибка называет стадию — скачивание vs задача',
      () async {
    // 1) Скачивание content падает (401) — стадия «загрузка файла».
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_stage_1',
            'status': 'pending',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_l3_stage_1')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_stage_1',
            'status': 'completed',
            'progress': 100,
          }),
        );
      }
      if (req.method == 'GET' &&
          path.endsWith('/videos/job_l3_stage_1/content')) {
        return _StubReply(401, jsonEncode(<String, dynamic>{
          'error': <String, dynamic>{'message': 'unauthorized'},
        }));
      }
      return _StubReply(404, '{}');
    };
    final events1 = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'стадия скачивания'},
        ],
        stream: false,
      )),
    );
    final failures1 = events1.whereType<GenerationFailure>().toList();
    expect(failures1, hasLength(1));
    expect(failures1.single.error.message, contains('скачать готовое видео'));
    expect(failures1.single.error.message, contains('загрузка файла'));
    expect(failures1.single.error.message, contains('HTTP 401'));
    expect(failures1.single.error.message, contains('сервер вернул код 401'));
    expect(failures1.single.jobId, 'job_l3_stage_1',
        reason: 'повтор может доскачать готовый ролик той же задачи');
    final jobs1 = await ActiveJobsStore.instance.loadAll();
    expect(jobs1.any((r) => r.jobId == 'job_l3_stage_1'), isTrue);

    // 2) Задача упала на сервере — стадия «задача», без «скачать».
    _handler = (req) async {
      final path = Uri.parse(req.url).path;
      if (req.method == 'POST' && path.endsWith('/videos')) {
        return _StubReply(
          202,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_stage_2',
            'status': 'pending',
          }),
        );
      }
      if (req.method == 'GET' && path.endsWith('/videos/job_l3_stage_2')) {
        return _StubReply(
          200,
          jsonEncode(<String, dynamic>{
            'id': 'job_l3_stage_2',
            'status': 'failed',
            'error': <String, dynamic>{
              'message': 'content policy violation',
            },
          }),
        );
      }
      return _StubReply(404, '{}');
    };
    final events2 = await _drain(
      AsyncJobExecutor().run(const GenerationRequest(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'test-key',
        model: 'bytedance/seedance-2.0',
        messages: <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'стадия задачи'},
        ],
        stream: false,
      )),
    );
    final failures2 = events2.whereType<GenerationFailure>().toList();
    expect(failures2, hasLength(1));
    expect(failures2.single.error.message,
        isNot(contains('скачать готовое видео')),
        reason: 'ошибка задачи не называется стадией скачивания');
    expect(failures2.single.error.message.toLowerCase(),
        contains('policy'));
  });
}
