// Живые тесты задачи I2-image-restore-chat: чат различает готовую
// картинку и видео при восстановлении, чинит зависшие карточки
// картинок и персистит прогресс опроса.
//
// Полный путь: UI (кнопка «Повторить» на _PartPending) → сервис
// (resumePendingJobById → GenerationService.resumeJob) → исполнитель
// (ImagesApiExecutor c resumeJobId, только GET /v1/media/{id}) →
// API → ответ (GenCompleted kind=image) → handleRestoredJobEvent →
// ImagePart в чате.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/app_state.dart';
import '../lib/core/generation/active_jobs_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/models/message_part.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/chat_screen.dart';
import '../lib/widgets/message_view.dart';

/// Сбрасывает мок SharedPreferences: операции хранилищ терпимы к сбоям,
/// поэтому отсутствие мока молча дало бы пустое хранилище.
void _resetPrefs() {
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

/// Даёт асинхронной загрузке хранилищ (ChatStore и пр.) завершиться
/// до создания тестовых данных — иначе поздняя загрузка могла бы
/// затереть созданные в тесте чаты.
Future<void> _settleStorage() async {
  await Future<void>.delayed(const Duration(milliseconds: 150));
}

/// Чат с парой «запрос → карточка ожидания [name] с jobId».
Future<dynamic> _seedPendingChat({
  required String userMessageId,
  required String replyMessageId,
  required String pendingName,
  required String jobId,
}) async {
  final chat = store.createChat();
  chat.messages
      .add(ChatMessage(id: userMessageId, role: 'user', content: 'кот'));
  final reply = ChatMessage(id: replyMessageId, role: 'assistant');
  reply.parts.add(PendingPart(name: pendingName, jobId: jobId));
  chat.messages.add(reply);
  await store.save();
  return reply;
}

/// Минимальный валидный PNG (1×1).
final Uint8List _pngBytes =
    base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4'
        '2mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

/// In-memory медиа-сервер Polza (Media API): считает вызовы.
/// Схема ответов — по докам https://polza.ai/docs/api-reference/media/...
class _I2MediaServer {
  /// POST /v1/media (создание новой задачи) — в тесте возобновления
  /// таких вызовов быть НЕ должно.
  int createPosts = 0;

  /// GET /v1/media/{id} — опрос статуса.
  int statusGets = 0;

  /// GET файлов результата.
  int fileGets = 0;

  final List<String> _paths = <String>[];

  Future<HttpClientResponse> respond(String method, Uri uri) async {
    _paths.add('$method $uri');
    final path = uri.path;
    if (method == 'POST' && path.endsWith('/v1/media')) {
      createPosts++;
      return _I2FakeResponse(
        200,
        utf8.encode(jsonEncode(<String, dynamic>{
          'id': 'unexpected',
          'object': 'media.generation',
          'status': 'failed',
          'created': 1700000000,
          'model': 'i2-image-model',
          'error': <String, dynamic>{
            'code': 'BAD_REQUEST',
            'message': 'новая задача не должна создаваться',
          },
        })),
        contentType: 'application/json',
      );
    }
    if (method == 'GET' && path.contains('/v1/media/aig_i2stuck1')) {
      statusGets++;
      // Первый опрос — completed: исполнителю не нужно ждать опросных
      // интервалов, тест завершается быстро.
      return _I2FakeResponse(
        200,
        utf8.encode(jsonEncode(<String, dynamic>{
          'id': 'aig_i2stuck1',
          'object': 'media.generation',
          'status': 'completed',
          'created': 1700000000,
          'completed_at': 1700000100,
          'model': 'i2-image-model',
          'data': <String, dynamic>{
            'url': 'https://i2media.test/files/i2-final.png',
          },
          'usage': <String, dynamic>{
            'input_tokens': 10,
            'output_tokens': 0,
            'cost_rub': 1.5,
            'cost': 1.5,
          },
        })),
        contentType: 'application/json',
      );
    }
    if (method == 'GET' && path.contains('/files/i2-final.png')) {
      fileGets++;
      return _I2FakeResponse(200, _pngBytes, contentType: 'image/png');
    }
    return _I2FakeResponse(
      404,
      utf8.encode(jsonEncode(<String, dynamic>{
        'error': <String, dynamic>{
          'code': 'NOT_FOUND',
          'message': 'нет такого маршрута в моке',
        },
      })),
      contentType: 'application/json',
    );
  }

  List<String> get paths => List<String>.unmodifiable(_paths);
}

class _I2FakeHeaders implements HttpHeaders {
  final Map<String, List<String>> _map = <String, List<String>>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    (_map[name] ??= <String>[]).add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name] = <String>[value.toString()];
  }

  @override
  void remove(String name, Object value) {
    _map[name]?.remove(value.toString());
  }

  @override
  void removeAll(String name) {
    _map.remove(name);
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _map.forEach(action);
  }

  @override
  String? value(String name) {
    final v = _map[name];
    return v == null || v.isEmpty ? null : v.first;
  }

  @override
  List<String>? operator [](String name) => _map[name];

  @override
  void noFolding(String name) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _I2FakeResponse extends Stream<List<int>> implements HttpClientResponse {
  _I2FakeResponse(this.statusCode, this.body, {String? contentType})
      : headers = _I2FakeHeaders() {
    if (contentType != null) {
      headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
  }

  final int statusCode;
  final List<int> body;
  final HttpHeaders headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      Stream<List<int>>.value(body).listen(
            onData,
            onError: onError,
            onDone: onDone,
            cancelOnError: cancelOnError,
          );

  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'Error';

  @override
  bool get isRedirect => false;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  bool get persistentConnection => false;

  @override
  int get contentLength => body.length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _I2FakeRequest implements HttpClientRequest {
  _I2FakeRequest(this.method, this.uri, this.server)
      : headers = _I2FakeHeaders();

  final String method;
  final Uri uri;
  final _I2MediaServer server;
  final HttpHeaders headers;

  @override
  Future<HttpClientResponse> close() => server.respond(method, uri);

  @override
  Future<HttpClientResponse> abort(
      [Object? error, StackTrace? stackTrace]) =>
      server.respond(method, uri);

  @override
  void write(Object? object) {}

  @override
  void writeln([Object? object]) {}

  @override
  void add(List<int> bytes) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _I2FakeHttpClient implements HttpClient {
  _I2FakeHttpClient(this.server);

  final _I2MediaServer server;

  Future<HttpClientRequest> _open(String method, Uri url) async =>
      _I2FakeRequest(method, url, server);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _open(method, url);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => _open('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => _open('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _I2HttpOverrides extends HttpOverrides {
  _I2HttpOverrides(this.server);

  final _I2MediaServer server;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _I2FakeHttpClient(server);
}

/// Мок path_provider: исполнитель материализует файл результата.
class _I2FakePathProvider extends PathProviderPlatform {
  Future<String> _temp(String prefix) async =>
      (await Directory.systemTemp.createTemp(prefix)).path;

  @override
  Future<String> getApplicationDocumentsPath() => _temp('i2_docs');

  @override
  Future<String> getApplicationSupportPath() => _temp('i2_support');

  @override
  Future<String> getTemporaryPath() => _temp('i2_tmp');

  @override
  Future<String> getDownloadsPath() => _temp('i2_downloads');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'I2-T-IMAGE-COMPLETED: GenCompleted картинки через restore даёт '
      'изображение, не видео', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img-user',
      replyMessageId: 'i2-img-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-img-job',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job',
      remoteUrl: 'https://img.i2.test/final.png',
      kind: AsyncJobRecord.kindImage,
    ));

    expect(
      reply.parts.whereType<VideoPart>(),
      isEmpty,
      reason: 'видео-карточка не должна ставиться на готовую картинку',
    );
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    final image = reply.parts.whereType<ImagePart>().first;
    expect(image.remoteUrl, 'https://img.i2.test/final.png');
  });

  test(
      'I2-T-IMAGE-COMPLETED (фоллбэк): вид картинки распознаётся по '
      'имени карточки ожидания, даже если executor не донёс kind',
      () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img2-user',
      replyMessageId: 'i2-img2-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-img-job2',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job2',
      remoteUrl: 'https://img.i2.test/fallback.png',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
  });

  test(
      'I2-T-IMAGE-COMPLETED (фоллбэк): вид картинки берётся из записи '
      'ActiveJobsStore', () async {
    _resetPrefs();
    await _settleStorage();
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImage,
      jobId: 'i2-img-job3',
      baseUrl: 'https://i2media.test',
      apiKey: 'key-i2',
      model: 'i2-image-model',
      prompt: 'кот',
    ));

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img3-user',
      replyMessageId: 'i2-img3-reply',
      // Имя без подсказки вида — вид разрешается записью хранилища.
      pendingName: 'Медиа инструмента',
      jobId: 'i2-img-job3',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job3',
      remoteUrl: 'https://img.i2.test/from-store.png',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
  });

  test('I2-T-VIDEO-UNCHANGED: GenCompleted видео остаётся видео', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-vid-user',
      replyMessageId: 'i2-vid-reply',
      pendingName: 'Генерация видео',
      jobId: 'i2-vid-job',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-vid-job',
      remoteUrl: 'https://vid.i2.test/clip.mp4',
      kind: AsyncJobRecord.kindVideo,
    ));

    expect(reply.parts.whereType<VideoPart>(), isNotEmpty);
    expect(reply.parts.whereType<ImagePart>(), isEmpty);
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
  });

  test(
      'I2-T-VIDEO-UNCHANGED (фоллбэк): без kind видео разрешается по '
      'имени карточки — регрессий нет', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-vid2-user',
      replyMessageId: 'i2-vid2-reply',
      pendingName: 'Генерация видео',
      jobId: 'i2-vid-job2',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-vid-job2',
      remoteUrl: 'https://vid.i2.test/clip2.mp4',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isNotEmpty);
    expect(reply.parts.whereType<ImagePart>(), isEmpty);
  });

  test(
      'I2-T-PROGRESS-PERSISTED: прогресс опроса персистится (не застывшие '
      '10%)', () async {
    _resetPrefs();
    await _settleStorage();

    await _seedPendingChat(
      userMessageId: 'i2-prg-user',
      replyMessageId: 'i2-prg-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-prg-job',
    );

    await handleRestoredJobEvent(GenProgress(jobId: 'i2-prg-job', percent: 10));
    await handleRestoredJobEvent(GenProgress(jobId: 'i2-prg-job', percent: 24));

    // «Перезапуск»: читаем сырые сохранённые данные из SharedPreferences.
    final prefs = await SharedPreferences.getInstance();
    double? maxProgress;
    for (final key in prefs.getKeys()) {
      final raw = prefs.getString(key);
      if (raw == null || !raw.contains('i2-prg-job')) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        continue;
      }
      void walk(Object? node) {
        if (node is Map) {
          for (final k in const <String>['progress', 'percent']) {
            final pr = node[k];
            if (pr is num) {
              final v = pr.toDouble();
              if (maxProgress == null || v > maxProgress!) maxProgress = v;
            }
          }
          for (final value in node.values) {
            walk(value);
          }
        } else if (node is List) {
          for (final e in node) {
            walk(e);
          }
        }
      }

      walk(decoded);
    }

    expect(maxProgress, isNotNull,
        reason: 'PendingPart с jobId должен быть сохранён в хранилище');
    expect(maxProgress! >= 20, isTrue,
        reason: 'сохранённый прогресс $maxProgress — не застывшие 10%');
  });

  testWidgets(
      'I2-T-STUCK-RETRY (UI): у зависшей карточки ожидания с jobId есть '
      '«Повторить»', (tester) async {
    _resetPrefs();
    await _settleStorage();

    final reply = ChatMessage(id: 'i2-stuck-ui-reply', role: 'assistant');
    reply.parts.add(PendingPart(name: 'Создание изображения', jobId: 'i2-stuck-ui'));
    final resumed = <String>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageView(message: reply, onResumePendingJob: resumed.add),
      ),
    ));
    await tester.pump();

    final button = find.byKey(const ValueKey('pending_resume_i2-stuck-ui'));
    expect(button, findsOneWidget);
    expect(find.text('Повторить'), findsOneWidget);
    await tester.tap(button);
    expect(resumed, <String>['i2-stuck-ui']);
  });

  test(
      'I2-T-STUCK-RETRY: возобновление опрашивает GET /v1/media/{id} той '
      'же задачи, POST /v1/media — 0 вызовов; после completed картинка '
      'появляется в чате', () async {
    _resetPrefs();
    PathProviderPlatform.instance = _I2FakePathProvider();
    await _settleStorage();

    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImage,
      jobId: 'aig_i2stuck1',
      baseUrl: 'https://i2media.test',
      apiKey: 'key-i2',
      model: 'i2-image-model',
      prompt: 'закат',
    ));
    final reply = await _seedPendingChat(
      userMessageId: 'i2-stuck-user',
      replyMessageId: 'i2-stuck-reply',
      pendingName: 'Создание изображения',
      jobId: 'aig_i2stuck1',
    ) as ChatMessage;

    final server = _I2MediaServer();
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _I2HttpOverrides(server);
    try {
      await resumePendingJobById('aig_i2stuck1');
    } finally {
      HttpOverrides.global = previousOverrides;
    }

    expect(server.createPosts, 0,
        reason: 'POST /v1/media не должен выполняться — задача та же');
    expect(server.statusGets, greaterThanOrEqualTo(1));
    expect(
      server.paths
          .any((p) => p.contains('GET') && p.contains('/v1/media/aig_i2stuck1')),
      isTrue,
      reason: 'опрос должен идти по GET /v1/media/{id} той же задачи',
    );

    // После completed картинка появляется в чате.
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
    expect(reply.parts.whereType<VideoPart>(), isEmpty);
  });
}
